chapter({
  id: "exchange",
  title: "QR, NFC & Files",
  intro: "Read a request, move data between devices and recognize the places where iOS takes over.",
  screens: [
    {
      id: "qr", title: "QR display & sharing",
      via: "Receive, Addresses or an export → QR code",
      images: ["test-request", "test-large-receive"], views: ["QRCodeView", "CopyText", "VerbatimText"],
      note: "The images in this guide are examples. Never pay a displayed address or share a private wallet export.",
      options: [
        ["Tap to enlarge", "Open the code in a larger view. Close returns to the original screen."],
        ["Copy", "Copy the associated text where offered. Clipboard handling is configurable.", "clipboard"],
        ["Share", "Open the iOS share sheet for a supported public request. Choose a destination or dismiss the sheet."],
        ["Write NFC", "Write an eligible payload to a compatible tag.", "nfc"],
        ["Data too large", "Use an available animated format or export a file when a single QR cannot represent the data.", "animated"]
      ]
    },
    {
      id: "animated", title: "Animated QR transfer",
      via: "Transaction review, signer, swap or label export → QR",
      images: ["test-animated", "test-label-export"], views: ["AnimatedTransfer", "QRCodeView"],
      options: [
        ["Format", "Where offered, choose UR, BBQr or Base64. Base64 uses one frame and accepts up to 2,100 input bytes."],
        ["UR", "Transfer the typed payload in a sequence of fragments, including crypto-psbt or bytes for supported exports."],
        ["BBQr", "Display a multipart stream. Label export uses the JSON variant."],
        ["Pause or Resume animation", "Stop or restart the current sequence. The center control shows the current frame and count."],
        ["Previous frame or Next frame", "Step through the sequence manually. Both ends wrap around."],
        ["Enlarge or Close", "Use the full-screen display while presenting the sequence."],
        ["Density and Brightness", "Adjust the animated QR preferences if the receiving scanner has difficulty.", "appearance"],
        ["Data too large for this format", "Choose another supported format or use file transfer.", "files"]
      ]
    },
    {
      id: "scan", title: "Scan a QR or import an image",
      via: "A supported input field → Scan QR",
      images: ["test-scan"], views: ["ScanButton", "ScanSheet", "CameraReader"],
      note: "Camera capture depends on the device and system permission. The calling screen validates the decoded data for its own purpose.",
      options: [
        ["Scan QR", "Allow camera access when prompted. Present a single code or keep a multipart sequence visible as progress fills."],
        ["Restart", "Clear the current fragments, progress and error state to begin another scan."],
        ["Import image", "Choose a QR image with the iOS photo picker. This remains available without the camera."],
        ["Camera unavailable", "Open Settings after denial, or Retry if the supported scanner is temporarily unavailable."],
        ["Invalid QR code", "Check the selected image or sequence. Restart a partial scan or select another image."],
        ["Complete", "Return the decoded payload to the calling form or review screen."],
        ["Cancel", "Close the scanner without applying a result."]
      ]
    },
    {
      id: "nfc", title: "Read & write NFC tags",
      via: "A supported request, PSBT or transaction → NFC",
      views: ["NFCReadButton", "NFCWriteButton"],
      note: "These are compatible NDEF tag operations on an NFC-capable iPhone. The app does not emulate an Android contactless card.",
      options: [
        ["Read and write NFC tags", "Enable the feature under Connectivity on a supported device.", "connectivity"],
        ["Read NFC", "Hold the top of the iPhone near one supported tag. Move other tags away if prompted."],
        ["Received via NFC", "Verify a payment request and select Continue to fill the form, or Cancel. A recognized transaction goes to its receiving control."],
        ["Checksum verified", "The read sheet distinguishes a verified checksum from a plain successful read."],
        ["Write NFC", "Confirm overwriting the tag. Anyone holding it can read the unencrypted data. An oversized PSBT needs a different transfer method.", "files"],
        ["Tag result", "Wait for the success message. A read-only or undersized tag cannot receive the data."],
        ["Cancel", "Dismiss the session or leave the originating screen to stop the exchange."]
      ]
    },
    {
      id: "files", title: "Files, exports & folders",
      via: "Import file, Export, Choose folder or an iOS document link",
      views: ["WalletExport"],
      note: "The system supplies the file and folder pickers. A receiving screen chooses its accepted content and size limits.",
      options: [
        ["Import file", "Select an accessible file. An empty, unreadable, oversized or incompatible file cannot be applied."],
        ["Open in Ibis", "Open a supported document from Files and inspect the proposed action.", "open-file"],
        ["Export", "Choose a location and filename and save the offered document. Dismiss the picker to cancel."],
        ["Backup or restore", "Use the dedicated encrypted full-wallet backup flow.", "backup"],
        ["Choose folder", "Grant access to a folder for Ark database snapshots. Change or forget that folder from Ark database.", "ark-backup"],
        ["Import image", "Use the photo picker in Scan QR for a code saved as an image.", "scan"]
      ]
    }
  ]
});
