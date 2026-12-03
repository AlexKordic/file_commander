"""H.264 export that preserves retained-image presentation times: one packet per captured image, at its measured time."""
from __future__ import annotations

from dataclasses import asdict, dataclass, replace
from fractions import Fraction
import json
import math
from pathlib import Path
import tempfile

from .core import MediaError, NS, asset, compile_timeline, digest, media_fingerprint, write_json
from .render import chapter_metadata, ffquote, narration_track, probe
from .speech import executable, run

TIMESCALE = 90_000
PRESETS = ('ultrafast', 'superfast', 'veryfast', 'faster', 'fast', 'medium', 'slow', 'slower', 'veryslow')
TUNES = ('film', 'animation', 'grain', 'stillimage')


@dataclass(frozen=True)
class Encoding:
    """How the movie is encoded. The defaults are the original additional export; a publication sets its own."""
    crf: float = 18
    threads: int = 4
    preset: str = 'medium'
    tune: str | None = None
    # The movie's size; None keeps the captured images' size. Scaling happens in the encoding pass (Lanczos).
    width: int | None = None
    height: int | None = None
    # 'source' keeps FFmpeg's default conversion and leaves the color untagged; 'bt709' converts with BT.709
    # coefficients and tags BT.709 primaries with the sRGB transfer, which browsers then show as the app drew it.
    color: str = 'source'
    # 'lessons' forces a keyframe where each lesson starts, so lesson and chapter jumps decode quickly.
    keyframes: str = 'auto'
    name: str = 'tutorial-vfr.mp4'
    report: str = 'validation-vfr.json'


def validate_options(crf, threads, encoding=None):
    if isinstance(crf, bool) or not isinstance(crf, (int, float)) or not math.isfinite(crf) or not 0 <= crf <= 51:
        raise MediaError('VFR CRF must be a finite number from 0 to 51 (lower means higher quality)')
    if isinstance(threads, bool) or not isinstance(threads, int) or not 1 <= threads <= 64:
        raise MediaError('Encoder threads must be 1–64')
    if encoding is None:
        return
    if encoding.preset not in PRESETS:
        raise MediaError(f'Unknown x264 preset {encoding.preset}')
    if encoding.tune is not None and encoding.tune not in TUNES:
        raise MediaError(f'Unknown x264 tune {encoding.tune}')
    if (encoding.width is None) != (encoding.height is None):
        raise MediaError('Give the movie both a width and a height, or neither')
    if encoding.width is not None and not (isinstance(encoding.width, int) and isinstance(encoding.height, int) and
                                           encoding.width >= 16 and encoding.height >= 16 and encoding.width % 2 == 0 and encoding.height % 2 == 0):
        raise MediaError('The movie needs even width and height of at least 16 pixels')
    if encoding.color not in ('source', 'bt709'):
        raise MediaError(f'Unknown color handling {encoding.color}')
    if encoding.keyframes not in ('auto', 'lessons'):
        raise MediaError(f'Unknown keyframe placement {encoding.keyframes}')
    if not encoding.name.endswith('.mp4') or '/' in encoding.name or not encoding.report.endswith('.json') or '/' in encoding.report:
        raise MediaError('The movie and its report are plain file names')


def narrated(timeline):
    """A movie gets a sound track only when the course has narration: silence would be a track with nothing in it."""
    return bool(timeline.get('narration'))


def lesson_keyframes(timeline):
    """The times at which lessons start, for -force_key_frames, as exact decimal seconds. FFmpeg compares them exactly
    with the frames' times on the 1/90000 clock, in microseconds, so each is the lesson's first frame tick rounded down to
    a microsecond: never after that frame, and after the one before it (frames are ticks apart)."""
    times = set()
    for lesson in timeline.get('lessons', []):
        tick = (lesson['start_ns'] * TIMESCALE + NS // 2) // NS
        micro = tick * 1_000_000 // TIMESCALE
        times.add(micro)
    return [f'{micro // 1_000_000}.{micro % 1_000_000:06d}' for micro in sorted(times)]


def image_timing(timeline):
    # Round absolute timestamps once, then subtract. Rounding every interval
    # independently would accumulate drift over thousands of images.
    points = [(frame['pts_ns'] * TIMESCALE + NS // 2) // NS for frame in timeline['frames']]
    end = (timeline['duration_ns'] * TIMESCALE + NS // 2) // NS
    durations = [right - left for left, right in zip(points, points[1:] + [end])]
    if not points or points[0] != 0 or any(duration <= 0 for duration in durations):
        raise MediaError('VFR image timestamps must remain distinct at 1/90000-second precision')
    return points, durations, end


def image_playlist(root, timeline, points, end):
    # ffconcat parses durations in microseconds, even when the PNG stream has a
    # 90 kHz time base. Convert rounded absolute ticks to that transport clock
    # before subtracting. Each input PTS then rescales back to the intended tick,
    # without accumulating the per-interval decimal/microsecond rounding error.
    micros = [(point * 1_000_000 + TIMESCALE // 2) // TIMESCALE for point in points + [end]]
    durations = [right - left for left, right in zip(micros, micros[1:])]
    rows = ['ffconcat version 1.0']
    for frame, duration in zip(timeline['frames'], durations):
        rows += ['file ' + ffquote(asset(root, frame['path'])), f'option framerate {TIMESCALE}',
                 f'duration {duration // 1_000_000}.{duration % 1_000_000:06d}']
    # No duplicate final image: its packet gets the measured final hold below.
    return '\n'.join(rows) + '\n'


def encoding_command(encoder, folder, movie, timeline, points, durations, end, encoding):
    audio = narrated(timeline)
    inputs = ['-f', 'concat', '-safe', '0', '-i', str(folder / 'frames-vfr.ffconcat')]
    if audio:
        inputs += ['-i', str(folder / 'narration-vfr.wav')]
    inputs += ['-i', str(folder / 'chapters-vfr.ffmetadata')]
    maps = ['-map', '0:v:0'] + (['-map', '1:a:0'] if audio else []) + ['-map_metadata', '2' if audio else '1']
    video = ['-c:v', 'libx264', '-crf', f'{encoding.crf:g}', '-preset', encoding.preset]
    if encoding.tune:
        video += ['-tune', encoding.tune]
    video += ['-threads', str(encoding.threads), '-pix_fmt', 'yuv420p']
    # Scaling and color conversion in the encoding pass: one lossy step, from the captured images.
    if encoding.width is not None or encoding.color == 'bt709':
        size = f'{encoding.width}:{encoding.height}' if encoding.width is not None else 'iw:ih'
        scale = f'scale={size}:flags=lanczos+accurate_rnd+full_chroma_int'
        if encoding.color == 'bt709':
            # FFmpeg 9 takes the stream's tags from the frames, not from the output options alone.
            scale += ':out_color_matrix=bt709:out_range=tv,setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1:range=tv'
        video += ['-vf', scale]
    if encoding.color == 'bt709':
        video += ['-colorspace:v', 'bt709', '-color_primaries:v', 'bt709', '-color_trc:v', 'iec61966-2-1', '-color_range:v', 'tv']
    if encoding.keyframes == 'lessons':
        video += ['-force_key_frames:v', ','.join(lesson_keyframes(timeline))]
    video += ['-fps_mode:v', 'vfr', '-enc_time_base:v', f'1:{TIMESCALE}', '-video_track_timescale', str(TIMESCALE),
              # The PNG demuxer's 90 kHz clock is not a 90,000-fps video.
              # Set x264's nominal rate separately, without an FFmpeg -r/fps filter.
              '-x264-params', f'fps={timeline["fps"]}/1:force-cfr=0',
              # Avoid reordered DTS shortening sparse holds in MP4. Every packet corresponds to exactly one retained
              # image, in presentation order. This comes after -tune, which would turn B-frames back on.
              '-bf', '0', '-bsf:v', f"setts=duration='if(eq(PTS,{points[-1]}),{durations[-1]},DURATION)'"]
    sound = ['-c:a', 'aac', '-b:a', '128k', '-ar', '48000'] if audio else ['-an']
    return ([encoder, '-v', 'warning', '-xerror', '-nostdin', '-y', '-err_detect', 'explode'] + inputs + maps + video + sound +
            ['-movflags', '+faststart', '-t', f'{end / TIMESCALE:.9f}', str(movie)])


def top_level_boxes(movie):
    """The order of an MP4's top-level boxes, to check that the index comes before the media (fast start)."""
    names = []
    with open(movie, 'rb') as data:
        while header := data.read(8):
            if len(header) < 8:
                break
            size, kind = int.from_bytes(header[:4], 'big'), header[4:].decode('latin-1')
            names.append(kind)
            if size == 1:
                size = int.from_bytes(data.read(8), 'big') - 8
            elif size == 0:
                break
            data.seek(size - 8, 1)
    return names


def verify_movie(movie, timeline, points, durations, end, encoding=Encoding()):
    info = probe(movie)
    video = next((s for s in info['streams'] if s['codec_type'] == 'video'), {})
    audio = next((s for s in info['streams'] if s['codec_type'] == 'audio'), None)
    if video.get('codec_name') != 'h264':
        raise MediaError('VFR export requires H.264 video')
    if narrated(timeline):
        if not audio or audio.get('codec_name') != 'aac':
            raise MediaError('A narrated VFR export requires AAC audio')
        if abs(float(audio.get('duration', 0)) - end / TIMESCALE) > 1024 / 48000 + .001:
            raise MediaError('VFR audio duration differs from its presentation timeline')
    elif audio:
        raise MediaError('A course without narration gets no sound track')
    size = (encoding.width, encoding.height) if encoding.width is not None else (timeline['width'], timeline['height'])
    if (video['width'], video['height']) != size:
        raise MediaError(f'VFR movie is {video["width"]}×{video["height"]}, not {size[0]}×{size[1]}')
    if video.get('pix_fmt') != 'yuv420p':
        raise MediaError('VFR movie is not 8-bit 4:2:0, which every browser decodes')
    if encoding.color == 'bt709' and (video.get('color_space'), video.get('color_primaries'), video.get('color_transfer')) != (
            'bt709', 'bt709', 'iec61966-2-1'):
        raise MediaError('VFR movie lacks its BT.709 and sRGB color tags')
    if Fraction(video['time_base']) != Fraction(1, TIMESCALE):
        raise MediaError('VFR movie lost its 1/90000-second time base')
    packets = json.loads(run([executable('ffprobe'), '-v', 'error', '-select_streams', 'v:0',
                             '-show_packets', '-show_entries', 'packet=pts,dts,duration,flags',
                             '-of', 'json', str(movie)], timeout=60).stdout)['packets']
    if len(packets) != len(points):
        raise MediaError(f'VFR image accounting failed: {len(points)} images, {len(packets)} packets')
    for index, (packet, at, duration) in enumerate(zip(packets, points, durations)):
        if packet.get('pts') != at or packet.get('dts') != at or packet.get('duration') != duration:
            raise MediaError(f'VFR frame {index} does not preserve its recorded presentation interval')
    if video.get('duration_ts') != end:
        raise MediaError('VFR video stream does not preserve its final image hold')
    if encoding.keyframes == 'lessons':
        for lesson in timeline.get('lessons', []):
            tick = (lesson['start_ns'] * TIMESCALE + NS // 2) // NS
            index = next((i for i, at in enumerate(points) if at >= tick), None)
            if index is not None and 'K' not in packets[index].get('flags', ''):
                raise MediaError(f'Lesson {lesson["id"]} does not start on a keyframe')
    boxes = top_level_boxes(movie)
    if 'moov' not in boxes or 'mdat' not in boxes or boxes.index('moov') > boxes.index('mdat'):
        raise MediaError('VFR movie does not start with its index, so it would not play before it has downloaded')
    run([executable('ffmpeg'), '-v', 'error', '-xerror', '-nostdin', '-err_detect', 'explode',
         '-i', str(movie), '-map', '0:v:0'] + (['-map', '0:a:0'] if audio else []) + ['-fps_mode:v', 'passthrough',
         '-f', 'null', '-'], timeout=max(180, end / TIMESCALE * 3))
    return info


def build_vfr(root, crf=18, threads=4, encoding=None):
    """Write only VFR artifacts; never rebuild the primary movie or player."""
    encoding = encoding or Encoding(crf=crf, threads=threads)
    validate_options(encoding.crf, encoding.threads, encoding)
    crf = encoding.crf
    root = Path(root).resolve()
    timeline = compile_timeline(root)
    points, durations, end = image_timing(timeline)
    playlist = image_playlist(root, timeline, points, end)
    encoder = executable('ffmpeg')
    render = root / 'render'
    render.mkdir(exist_ok=True)
    movie = render / encoding.name
    width, height = (encoding.width, encoding.height) if encoding.width is not None else (timeline['width'], timeline['height'])
    print(f'Encoding VFR: {len(points)} images at {timeline["width"]}×{timeline["height"]} into {width}×{height}, '
          f'{end / TIMESCALE:.2f}s, CRF {crf:g}, {"narrated" if narrated(timeline) else "no sound track"}', flush=True)
    # Keep an earlier successful VFR export until its replacement is verified.
    # All work files are private, including audio, so existing CFR inputs and
    # concurrent VFR encodes cannot be changed underneath the encoder.
    with tempfile.TemporaryDirectory(prefix='.vfr-', dir=render) as scratch:
        stage = Path(scratch)
        (stage / 'frames-vfr.ffconcat').write_text(playlist)
        if narrated(timeline):
            narration_track(root, timeline, stage / 'narration-vfr.wav')
        (stage / 'chapters-vfr.ffmetadata').write_text(chapter_metadata(timeline))
        temporary = stage / movie.name
        command = encoding_command(encoder, stage, temporary, timeline, points, durations, end, encoding)
        run(command, timeout=max(180, end / TIMESCALE * 12))
        measured = verify_movie(temporary, timeline, points, durations, end, encoding)
        result = dict(schema=1, status='passed', timing='vfr', crf=crf, preset=encoding.preset,
                      encoding=asdict(encoding), narrated=narrated(timeline),
                      duration_ns=timeline['duration_ns'], video_duration_ticks=end,
                      measured_duration=float(measured['format']['duration']),
                      source_width=timeline['width'], source_height=timeline['height'],
                      width=width, height=height, frames=len(points),
                      lessons=len(timeline['lessons']), steps=len(timeline['steps']),
                      time_base=f'1/{TIMESCALE}', max_timestamp_rounding_ns=math.ceil(NS / (2 * TIMESCALE)),
                      min_frame_duration_ticks=min(durations), max_frame_duration_ticks=max(durations),
                      all_packets_decoded=True, source_frame_accounting='passed',
                      video_sha256=digest(temporary), video_bytes=temporary.stat().st_size,
                      rendered_media_sha256=media_fingerprint(timeline),
                      encoder=run([encoder, '-version'], timeout=10).stdout.splitlines()[0],
                      encode_command=encoding_command(encoder, render, movie, timeline, points, durations, end, encoding),
                      checks=['capture-integrity', 'one-packet-per-image', 'recorded-timestamps', 'frame-durations',
                              'final-image-hold', 'audio-duration' if narrated(timeline) else 'no-sound-track', 'size', 'pixel-format',
                              'color-tags' if encoding.color == 'bt709' else 'color-untagged',
                              'lesson-keyframes' if encoding.keyframes == 'lessons' else 'encoder-keyframes', 'fast-start', 'full-decode'],
                      browser_qualification='not yet run')
        for name in ('frames-vfr.ffconcat', 'narration-vfr.wav', 'chapters-vfr.ffmetadata', movie.name):
            if (stage / name).exists():
                (stage / name).replace(render / name)
    write_json(root / encoding.report, result)
    print(f'Created {movie} ({result["video_bytes"] / 1_000_000:.2f} MB); '
          'recorded images and primary exports unchanged', flush=True)
    return result
