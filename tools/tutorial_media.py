#!/usr/bin/env python3
"""FC adapter for narrated tutorial media. See doc/tutorial_recording.md."""
import os
import sys
sys.dont_write_bytecode = True
for key in ('FC_FRESH_BIN', 'FC_NATIVE_RICH_COMPOSE', 'FC_NATIVE_MEASURED_TABLES'):
    os.environ.pop(key, None)
from pathlib import Path
from tutorial_media.cli import main

if __name__ == '__main__':
    arguments = sys.argv[1:]
    # File Commander's publication: one command, with the project's own config.
    if arguments[:1] == ['publish'] and '--config' not in arguments:
        arguments += ['--config', str(Path(__file__).resolve().parent / 'tutorial_publish.json')]
    main(arguments)
