# Sticker Press

Open a folder of PNG or JPEG stickers and send one copy of each to a Phomemo M02 Pro over Bluetooth. A single Swift 6 / SwiftUI target runs on macOS 26+, iPhone and iPad with iOS/iPadOS 26+.

1. Turn on the printer and release its connection in any other printing app.
2. Click **Connect M02 Pro** and allow Bluetooth access. The app selects the first matching M02 Pro it finds. Its battery percentage appears beside its name and refreshes about once a minute while idle or between stickers. A dash means the printer has yet to report a percentage.
3. Drop individual PNG or JPEG images to add them to the queue. The dropped files become the print selection. Choosing or dropping a folder opens a fresh batch. The queue uses Finder-style filename order and includes images directly inside that folder.
4. Select a file to inspect the black and white print preview. Choose the artwork width (10–48 mm) for your continuous roll. For a being.at export, this width covers both panels together.
5. Set **Print density** to Light, Standard, or Dark. Standard keeps the original density. Density adjusts thermal output and the black-and-white preview shows the raster pattern.
6. Tick the files to print, or use Command/Shift selection on Mac. On iPhone open **Stickers** to select files. With an empty selection, **Print remaining** sends every unprinted file. Selecting a previously printed sticker lets you explicitly reprint it.
7. Keep the app in the foreground while printing. **Stop after sticker** keeps unsent files selected. If a completion is uncertain, check the paper and resolve that sticker before continuing.

A green **Printed** label follows each confirmation. Print history is local to this device and folder, saved in Application Support. A changed filename, file size, or modification date makes a file eligible again. For jobs printed with the older build, select their files and use **Selection → Mark selected as printed**.

Open StickerPress.xcodeproj in Xcode and run the StickerPress scheme on My Mac or your iOS device. Device installation requires a provisioning team for the bundle ID. The project includes its generated Xcode files. To regenerate after changing project.yml, run xcodegen generate.

The Bluetooth framing and completion event follow the [M02 Pro protocol notes](https://github.com/s04/phomemo/blob/main/PROTOCOL.md). Verification with a printer double covers queue sequencing and interrupted jobs. To run those checks on a Mac with Xcode:

    xcrun swiftc -swift-version 6 StickerPress/Raster.swift StickerPress/Queue.swift Validation/BatchCheck.swift -o /tmp/StickerPressCheck && /tmp/StickerPressCheck
