# Memory

- [2026-12-20] iOS check build (no iOS platform installed, so no -scheme builds): in ios/, `xcodebuild -project DiceTherapy.xcodeproj -target DiceTherapy -sdk iphoneos -arch arm64 -configuration Debug SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build` (SYMROOT needed for the local package).
- [2026-12-20] XcodeGen is at ~/.local/opt/xcodegen/bin/xcodegen (not on PATH): regenerate with `cd ios && ~/.local/opt/xcodegen/bin/xcodegen generate` after adding/removing files.
- [2026-12-20] iOS kernel tests (PatternPlayer, plain C++ on Mac): in ios/, `clang++ -std=c++17 -O1 -Wall -Wextra -IShared/Kernel -IPackages/DiceSequencer/Sources/DTPattern/include Tests/Kernel/pattern_player_test.cpp -o build/pattern_player_test && build/pattern_player_test`. Sequencer golden tests: `swift test` in ios/Packages/DiceSequencer.
