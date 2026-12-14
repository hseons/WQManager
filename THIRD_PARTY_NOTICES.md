# Third-Party Notices

HDmanager application code is licensed under GNU GPL version 3 or later. The
complete GPL v3 text is included in `LICENSE`. No warranty is provided.

## Included or adapted GPL code

### WQFiles

- Project: Worse Query Files
- Repository: https://github.com/kolbicz/WQFiles
- Author: kolbicz
- License: GPL-3.0-or-later
- Included/adapted: container access, container enumeration, Launch Services
  display-name lookup, filesystem safety helpers, and related support code
  derived from `WQAccess`, `WQLaunchServices`, `WQAppsSupport`, and
  `WQCacheSafety`.
- Upstream copyright notices in the source files are preserved.

### worse_query

- Project: worse_query
- Repository: https://github.com/forcequitOS/worse_query
- Author: Taj C (forcequit / forcequitOS)
- License: GPL-3.0-or-later as stated in the upstream source notices.
- Role: sandbox-extension technique used by WQFiles and the earlier WQManager
  container-access layer. HDmanager uses hotd0g for container access instead.

### hotd0g

- Project: hotd0g
- Repository: https://github.com/lostfnm/hotd0g
- Author: Simon Münch (lostfnm)
- License: GPL-3.0
- Included/adapted: `Hotd0gShim.h` and `Hotd0gShim.m` are adapted from the
  upstream hotd0g client. They implement the `siriactionsd` XPC connection and
  the PhotosFileProvider bookmark route used by the HDmanager target.
- Upstream copyright notices are preserved in the source files.
- The full upstream copy and its `UPSTREAM-LICENSE` are kept locally under
  `research/hotd0g-probe/`, which is not part of the published repository.

### blobswap

- Project: blobswap
- Repository: https://github.com/YangJiiii/blobswap
- Authors: YangJiiii, rooootdev
- License: GPL-3.0
- Included/adapted: the activation-helper token flow and the idea of consuming a
  token issued by a separately signed helper process. HDmanager's token store,
  clipboard import and activation page are an independent Objective-C adaptation
  of that interface.
- Facet's token-import UI was used as a behavioral reference; its implementation
  is not copied. See https://github.com/huami1314/Facet.

## Design and workflow references

### KAMUI

- Project: KAMUI
- Repository: https://github.com/murk-sus/kamui-escape
- Author: murk-sus
- Role: reference for container enumeration using `fsgetpath`.
- Status: no independent KAMUI source bundle is included.

### GestaltX

- Project: GestaltX
- Repository: https://github.com/huamidev/GestaltX
- Author: huamidev
- License: GPL-3.0
- Role: reference for the about, license, bilingual documentation, and safety
  presentation patterns.
- Status: no GestaltX source files or assets are included in HDmanager.

## Interface and maintenance

### JoiHouse

- Author: JoiHouse
- Profile: https://github.com/JoiHouse
- Role: interface redesign and day-to-day maintenance of WQManager; the
  interface is reused by HDmanager.

Each upstream project retains its own copyright and license. A reference to an
upstream project does not imply endorsement or affiliation.

## Apple frameworks

HDmanager links Apple platform frameworks. Apple SDK headers, binaries, and
documentation are not redistributed by this repository.

Apple, iOS, and related names are trademarks of Apple Inc. HDmanager is not
affiliated with Apple or with the developers of managed apps.

