# Rebuilding the storyboard images

The reader is in [Storyboard](../../Storyboard/index.html). Its PNGs come from two separate sources.

* The regular simulator UI tests launch Ibis with isolated storage and public fixtures. Their images use the `test-` prefix.
* The simulator-only target in this directory renders SwiftUI pages from IbisKit with a disposable in-memory key store. It uses synthetic history, coins, channel data and provider states. It never submits payments. The previews document visible controls and do not test provider behavior. The renderer is separate from the application target.

Use only fresh test simulators. Review all captures before sharing. Never include a private recovery phrase, credentials or personal wallet data.

The multisig preview uses a synthetic previous transaction and two local signers on a three-signature policy. The renderer checks the signature count before capturing it. The biometric example configures the disposable vault without an app PIN. It cannot verify a phone’s biometric sensor. The donation screenshot displays the project’s public Bitcoin request. Do not send funds while testing.

## Check the guide and build the PDF

Open [the reader](../../Storyboard/index.html) directly in a modern browser. Keep the entire folder together when copying it. The reader needs no server, libraries or internet connection. Its Print action includes all entries and one representative image or diagram per sheet. The separate PDF includes every capture, a clickable contents page, chapter indexes and cross-references.

Run the following from `ios` with Node.js 18 or later. The validation script checks all chapter imports, control links, local resources, images, search examples, the Android routes in `app/src/main/java/github/aeonbtc/ibiswallet/navigation/Screen.kt`, iOS navigation destinations and named SwiftUI types in `Core`. When either app adds a screen, update its chapter and the corresponding entries in `Storyboard/android.js`. It cannot verify the wording or behavior of individual controls. Compare those with the Swift code when changing a screen.

```sh
node Tools/Storyboard/validate.mjs
```

The optional PDF generator uses Python 3.10 or later, Pillow and ReportLab. It reads the same data after validation. The default destination is `output/pdf/Ibis-Wallet-Storyboard.pdf`. The output is generated locally and excluded from Git.

```sh
python3 -m venv .build/story-pdf-env
.build/story-pdf-env/bin/python -m pip install reportlab pillow
.build/story-pdf-env/bin/python Tools/Storyboard/pdf.py
```

## Simulator previews

Run the following from the `ios` folder on an Apple Silicon Mac with Xcode and XcodeGen. Select a bootable iPhone SE (3rd generation) simulator for the compact frames.

```sh
xcrun simctl list devices available
bash Tools/Storyboard/capture.sh "$SIMULATOR_UUID"
```

The script generates a separate project in `.build`, builds the test host, opens the simulator and prints a unique output directory. Review the PNGs there, including any scrolled sections. The program does not interact with other apps.

## UI test images

Run the [simulator suite](../../README.md#build) on iPhone 17. To include the rotation screenshot, run the import and reopen test on iPad too. After each run export attachments from the result path printed by Xcode.

```sh
xcrun xcresulttool export attachments --path "$RESULT_PATH" --output-path .build/phone-images
```

After reviewing the frames and test attachments, copy the approved screenshots into the reader with the command below. Replace the directory variables with actual paths from the previous steps. List the newest matching phone test first. You can omit either input flag to update only the other set.

```sh
python3 -B Tools/Storyboard/collect.py --frames "$FRAMES" --tests .build/phone-images "$IPAD_IMAGES"
```

The collector only imports named attachments. It leaves older images for cases missing from a partial run and prints their names. Review `git diff` and remove obsolete frames when changing a screen.
