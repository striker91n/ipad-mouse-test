# MouseTest

Minimal iPadOS 16+ UIKit test app for verifying mouse/pointer input inside LiveContainer:
GCMouse inventory + raw events (move, buttons, auxiliary buttons, scroll), UIKit hover /
indirect-pointer touches / pan / scroll recognizers, and `prefersPointerLocked` pointer lock
toggled only by a direct finger tap on the bottom footer.

- Bundle id: `com.familypc.mousetest`
- Display name: `MouseTest`
- Device family: iPad only (`TARGETED_DEVICE_FAMILY=2`), full screen, all orientations
- Event log: `Documents/mouse-test.log` (line format `t_ms=<epoch_ms>\tmono=<CACurrentMediaTime>\tsrc=GC|UIKIT|SYS\ttype=<...>\t<fields...>`)
- Unsigned IPA is built by GitHub Actions (`macos-15`, xcodegen + xcodebuild
  `-sdk iphoneos -configuration Release CODE_SIGNING_ALLOWED=NO`) and uploaded as the
  `MouseTest-ipa` artifact. LiveContainer ad-hoc signs guest apps on install.

No network, no destructive actions. Direct finger touches are excluded from mouse logs
except a finger tap inside the footer, which toggles pointer lock.
