# Third-party software

FC's original code is licensed under [MIT](LICENSE). This grant does not
replace the licenses of dependencies or vendored files. Existing copyright
notices in third-party source must be retained.

| Component | Version/source | Terms | License copy |
| --- | --- | --- | --- |
| Boost, including the modified `boost/filesystem` subtree | Boost 1.90.0; subtree at the FC revision | Boost Software License 1.0 | [BSL-1.0](licenses/boost/LICENSE_1_0.txt) |
| Modified FTXUI | Exact commit in `dependencies.json`; [FC fork](https://github.com/AlexKordic/FTXUI) | MIT, copyright Arthur Sonzogni | [MIT](licenses/ftxui/LICENSE) |
| LuaJIT, including incorporated Lua and dlmalloc code | Exact commit in `dependencies.json`; [upstream](https://github.com/LuaJIT/LuaJIT) | MIT for LuaJIT/Lua; public domain for dlmalloc | [Complete upstream notices](licenses/luajit/COPYRIGHT) |
| 7-Zip: the archive library `7z.so` | 26.04; fingerprinted source tarball in `dependencies/`; built without RAR (`DISABLE_RAR=1`) | GNU LGPL 2.1 or later for most files, BSD 3-clause and 2-clause for a few, public domain where a file says so; copyright Igor Pavlov. `7z.so` is a separate shared library that `fc` loads at run time. The source tarball also contains RAR code under the unRAR license restriction, which FC does not compile. | [7-Zip license](licenses/7zip/License.txt), [LGPL 2.1](licenses/7zip/copying.txt) |
| Fresh editor | Exact commit and integration bundle in `dependencies.json`; [FC fork](https://github.com/AlexKordic/fresh), [upstream](https://github.com/sinelaw/fresh) | GPL-3.0-or-later; embedded assets and Rust dependencies retain their own terms | [GPLv3](licenses/fresh/LICENSE) |
| SwiftTerm (macOS app only) | 1.11.2, pinned in `macos/Package.swift`; [upstream](https://github.com/migueldeicaza/SwiftTerm) | MIT, copyright Miguel de Icaza, the xterm.js authors and others | [MIT](licenses/swiftterm/LICENSE) |
| SwiftProtobuf (macOS app only) | 1.38.1, pinned in `macos/Package.swift`; [upstream](https://github.com/apple/swift-protobuf) | Apache-2.0 with the Runtime Library Exception, copyright Apple Inc. and the Swift project authors | [Apache-2.0](licenses/swift-protobuf/LICENSE.txt) |

When Fresh links a non-system native library, the macOS packager copies that
library into `Contents/Frameworks`, relocates its load paths and signs it with
the app. This includes liblzma from XZ Utils on Homebrew builds; its upstream
`COPYING` identifies liblzma as BSD Zero Clause licensed. Available license
texts accompany each copied library under
`Contents/Resources/licenses/native-libraries`, and `native-libraries.json`
lists the copied libraries. System frameworks and libraries remain external.

FC starts Fresh as a separate executable and communicates with it through its
command-line/session interface. It does not link Fresh code into `fc`. FC's MIT
license does not license `fresh`, its remote agent, or its dependencies under MIT.
The separate-program distribution must preserve users' rights under each
component's license; see GPLv3's discussion of aggregates in
[section 5](https://www.gnu.org/licenses/gpl-3.0.html#section5).

The macOS app also carries a copy of Fresh's built-in theme files (`crates/fresh-editor-core/themes/*.json` of the pinned Fresh source), unchanged, in `Contents/Resources/FreshThemes`. The Git view reads their `syntax` colors as data to color diffs the way the Editor colors text; no Fresh code is linked or run for it. The files are part of Fresh and keep its license, GPL-3.0-or-later.

## Published source and binary distributions

The pinned commits, checksum-verified SDK source, modified Boost subtree, and
Fresh integration bundle identify the source inputs. The bundle is additional
Git history, not a complete standalone Fresh source archive.

Before publishing binaries containing Fresh, provide the corresponding source
for that exact version, including modified source, build scripts, lockfile and
the non-system dependency sources needed to build it. Publish that archive
alongside the binary download, with clear source instructions, as described in
[GPLv3 section 6](https://www.gnu.org/licenses/gpl-3.0.html#section6).
An upstream URL and a patch bundle alone are not our binary-release procedure.

The distribution includes FC's license, this inventory, the dependency notices,
Fresh's separate asset notices, and the source instructions. Rust crate
attributions also need review for the exact default-feature `fresh-editor`
build and target; some published crates omit separate license files. Do not
interpret the top-level inventory as a completed transitive-license audit.
The procedure for producing the Fresh source archive is in
[Fresh source for binary releases](doc/dev/building.md#fresh-source-for-binary-releases).
