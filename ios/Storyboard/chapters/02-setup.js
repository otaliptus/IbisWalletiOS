chapter({
  id: "setup",
  title: "Create & import",
  intro: "Start from a new seed, restore an existing wallet or arrange a multisig quorum.",
  screens: [
    {
      id: "generate", title: "Generate Wallet",
      via: "No wallet or Manage Wallets → Generate Wallet",
      images: ["generate"], views: ["GenerateView", "AdvancedWalletFields", "BirthdayField"],
      options: [
        ["Wallet name", "Enter a unique name up to 100 characters. Names are compared without regard to case."],
        ["Address type", "Choose Legacy, SegWit or Taproot. SegWit is selected initially. Nested SegWit is available on import."],
        ["Seed words", "Choose 12 or 24 words."],
        ["Passphrase (optional)", "Use exactly the same passphrase when restoring. It is separate from the wallet PIN."],
        ["Dice rolls", "Leave off for device randomness. When enabled, enter only rolls from 1 to 6. Use at least 50 rolls for 12 words or 100 for 24. This mode uses only the rolls."],
        ["Advanced", "Set a custom derivation path, a gap limit from 1 to 5,000 (default 20) and an optional birthday block height."],
        ["Birthday height", "Leave blank or enter a positive Bitcoin block height. If the chain tip is known, it is the highest accepted value. Import uses the same rule."],
        ["Generate", "Validate the inputs and display the recovery phrase. The wallet is saved at the next step.", "record-seed"]
      ]
    },
    {
      id: "record-seed", title: "Record the recovery phrase",
      via: "Generate Wallet → Generate",
      views: ["WordGrid", "GenerateView"],
      note: "The numbered words are deliberately omitted from the storyboard. The app displays them privately during setup.",
      options: [
        ["Recovery phrase", "Read the numbered words in order. A reminder appears when a passphrase is also required."],
        ["Master fingerprint", "Compare the eight hexadecimal characters with the expected wallet. A passphrase affects this value."],
        ["Copy seed phrase", "Copy only the words to the local clipboard. The copy expires after one minute."],
        ["Regenerate", "Generate again and clear the backup acknowledgment. Ibis clears the old seed copy if it is still on the clipboard. The same dice rolls reproduce the same words."],
        ["SeedQR", "Display the words as a numeric QR. Tap to enlarge and close to return. The passphrase stays separate."],
        ["I have backed up my recovery phrase", "Enable the creation button only after recording the words."],
        ["Create Wallet", "Validate the wallet and store it. During duress setup the new wallet is prepared for the separate profile.", "home"],
        ["Back", "Discard these displayed words and return to setup with the backup acknowledgment cleared.", "generate"]
      ]
    },
    {
      id: "import", title: "Import Wallet",
      via: "No wallet or Manage Wallets → Import Wallet",
      images: ["import", "import-2", "test-large-entry"], views: ["ImportView", "Field", "SecretInput", "VisibleSeedSuggestions"],
      note: "Changing the import type clears the previous material, passphrase, fingerprint and path, and hides private input again.",
      options: [
        ["Wallet name", "Supply a unique name. Duplicate names and duplicate wallet sources are rejected."],
        ["Seed phrase", "Enter BIP39 words or a numeric SeedQR. Use the local word suggestions and count to check the phrase.", "import-seed"],
        ["Electrum", "Restore an Electrum seed with its own format detection.", "import-electrum"],
        ["Extended key", "Import a public or private account and its origin.", "import-account"],
        ["Descriptor", "Use a public or signing descriptor, a pair, or a supported wallet configuration.", "import-descriptor"],
        ["Bitcoin address", "Watch a single address.", "watch"],
        ["Private key (WIF)", "Add an individual key. Sweep is a separate tool.", "wif"],
        ["Liquid descriptor", "Add a confidential watch-only wallet. Unavailable in duress setup.", "import-liquid"],
        ["Show", "Reveal or conceal the entry. The count remains visible for words."],
        ["Scan QR or Choose file", "Decode the account type and populate detected values. Files are limited to 512,000 bytes. CompactSeedQR is decoded from image scans in seed mode.", "scan"],
        ["Lightning node", "Open a node connection form outside duress setup.", "node-setup"],
        ["Multisig", "Create a policy or attach local signers to a configuration.", "multisig"]
      ]
    },
    {
      id: "import-seed", title: "Seed phrase",
      via: "Import Wallet → Seed phrase",
      images: ["import", "import-2"], views: ["ImportView", "VisibleSeedSuggestions", "AdvancedWalletFields"],
      options: [
        ["Seed phrase", "Enter the words in order. Completion uses the local word list. The wallet checks the phrase and checksum before saving."],
        ["Passphrase (optional)", "Supply the original extension, including any spaces that are part of it."],
        ["Address type", "Choose Legacy, Nested SegWit, SegWit or Taproot."],
        ["Advanced", "Use the original custom derivation path if required. Set gap limit and optional birthday height."],
        ["Import Wallet", "Save and open the wallet. Compare its receive address with the original before use.", "receive"]
      ]
    },
    {
      id: "import-electrum", title: "Electrum seed",
      via: "Import Wallet → Electrum",
      images: ["import-electrum", "import-electrum-2"], views: ["ImportView"],
      options: [
        ["Electrum", "Type or scan the phrase. The wallet detects the supported Electrum format and reports unrecognized seeds."],
        ["Passphrase (optional)", "Enter the original seed extension."],
        ["Advanced", "Override the derivation path, gap limit or birthday height if needed."],
        ["Import Wallet", "Open the restored Bitcoin account. Additional seed-based networks require a BIP39 wallet.", "home"]
      ]
    },
    {
      id: "import-account", title: "Extended key",
      via: "Import Wallet → Extended key",
      images: ["import-account", "import-account-2"], views: ["ImportView", "AdvancedWalletFields"],
      options: [
        ["Extended key", "Enter an xpub for watching or an account private key for signing. Origin-prefixed keys and supported hardware exports can supply metadata."],
        ["Address type", "Choose Legacy, Nested SegWit, SegWit or Taproot. Select the intended script before reading a multi-account export."],
        ["Master fingerprint", "Confirm the eight hexadecimal characters against the signer when known."],
        ["Advanced", "Check the account path, gap limit and birthday height. An inconsistent origin or script can prevent import."],
        ["Import Wallet", "Check the first receive and change addresses after importing.", "addresses"]
      ]
    },
    {
      id: "import-descriptor", title: "Descriptor",
      via: "Import Wallet → Descriptor",
      images: ["import-descriptor"], views: ["ImportView"],
      options: [
        ["Descriptor", "Enter external and change descriptors or a supported multipath expression. Invalid checksums or incompatible branches fail validation."],
        ["Multisig configuration", "For a policy with optional local cosigners, use the dedicated import flow.", "multi-import"],
        ["Advanced", "Choose a gap limit and optional birthday block height."],
        ["Import Wallet", "Open the descriptor wallet. A public descriptor can prepare transactions for an external signer.", "send"]
      ]
    },
    {
      id: "watch", title: "Watch an address",
      via: "Import Wallet → Bitcoin address",
      images: ["import-address", "watch-only"], views: ["ImportView", "WalletTabs"],
      options: [
        ["Bitcoin address", "Enter a plain Bitcoin address. Payment URIs and silent payment addresses cannot be added as single addresses."],
        ["Advanced", "Check the stored gap limit and birthday height."],
        ["Import Wallet", "Track balance and history for the address. It has no private key or derivation tree.", "balance"],
        ["Send → Broadcast Transaction", "Prepare and sign elsewhere, then review the final transaction here.", "broadcast"]
      ]
    },
    {
      id: "wif", title: "Private key (WIF)",
      via: "Import Wallet → Private key (WIF)",
      images: ["import-wif"], views: ["ImportView"],
      options: [
        ["Private key (WIF)", "Enter the original key in the hidden field. Use Show only in a private place."],
        ["Address type", "Select the matching Legacy, Nested SegWit, SegWit or Taproot script."],
        ["Advanced", "Review the gap limit and optional birthday height."],
        ["Import Wallet", "Validate and keep the key as a separate wallet.", "home"],
        ["Sweep instead", "To transfer the available funds into an existing wallet, use Sweep Private Key.", "sweep"]
      ]
    },
    {
      id: "import-liquid", title: "Liquid watch-only",
      via: "Layer 2 Options → Import Liquid watch-only, or Import Wallet → Liquid descriptor",
      images: ["import-liquid"], views: ["ImportView", "LayerOptions"],
      note: "A confidential descriptor can contain a blinding key. Keep it private even if it cannot authorize spending.",
      options: [
        ["Liquid descriptor", "Enter or scan a compatible confidential descriptor. The Liquid SDK validates it."],
        ["Advanced", "Check the gap limit. The shared import form also shows the optional birthday height."],
        ["Import Wallet", "Open the Liquid network and use a separate signer when spending.", "liquid"]
      ]
    },
    {
      id: "multisig", title: "Multisig policy",
      via: "Manage Wallets → Multisig → Create",
      images: ["multisig", "multisig-2"], views: ["MultisigView"],
      options: [
        ["Create or Import", "Choose the mode before adding cosigners or generating a phrase.", "multi-import"],
        ["Wallet name", "Choose a unique name now or edit it at review."],
        ["Script type", "Choose P2WSH, P2SH-P2WSH, P2SH or P2TR before adding keys."],
        ["Required signatures", "Set the threshold from one to the number of cosigners. Use 2 to 15 distinct accounts."],
        ["Sort public keys", "Enable a sorted quorum or preserve entry order. Taproot uses multi_a in the displayed order."],
        ["Cosigner derivation path", "Check the path for the selected script. Changing the script supplies its default path."],
        ["Add cosigner", "Use a public account or derive a local signing account.", "cosigner"],
        ["Review", "Continue once enough distinct keys are present.", "multi-review"]
      ]
    },
    {
      id: "multi-import", title: "Import a multisig setup",
      via: "Multisig → Import",
      images: ["test-multi-import"], views: ["MultisigView"],
      options: [
        ["Configuration", "Paste a descriptor, BSMS, Coldcard, Caravan or compatible JSON configuration."],
        ["Choose file or Scan QR", "Read the configuration from Files or a supported QR, up to 512,000 bytes.", "scan"],
        ["Local signer", "Optionally attach matching signers. With none, the wallet stays watch-only.", "cosigner"],
        ["Review", "Verify the imported script, threshold and origins. A mismatched batch of local signers is rejected.", "multi-review"]
      ]
    },
    {
      id: "cosigner", title: "Add a cosigner",
      via: "Multisig → Add cosigner",
      images: ["multisig-2"], views: ["MultisigView", "WordGrid"],
      options: [
        ["Public key", "When creating, enter the origin and xpub or scan the cosigner’s QR for the selected script."],
        ["Local signer → Use existing wallet", "Unlock an available seed wallet and approve deriving the matching account."],
        ["Seed phrase and optional passphrase", "Derive a signing account from the supplied words. When importing, paste a matching origin-prefixed xprv or one signer per line."],
        ["Generate 24 words", "When creating, record the newly generated seed. Only the derived cosigner key is kept here."],
        ["I saved the recovery phrase or Discard", "Acknowledge the backup before adding the generated signer, or discard the unused words."],
        ["Add cosigner or Remove", "Add distinct keys, inspect their origins or remove a cosigner before review.", "multi-review"]
      ]
    },
    {
      id: "multi-review", title: "Verify the quorum",
      via: "Multisig → Review",
      images: ["test-multisig-policy"], views: ["MultisigView", "MultisigExportControls"],
      options: [
        ["Required signatures and local signers", "Check whether the device can spend alone, partly sign or only watch. Investigate shared fingerprints or unusual paths."],
        ["Addresses", "Compare receive addresses 0 through 2 and change address 0 on the signing devices."],
        ["Wallet configuration", "Save a public configuration independently of the private backups.", "multi-export"],
        ["I verified the configuration", "Acknowledge verification before Save becomes available."],
        ["Save", "Save the named wallet with the verified policy.", "home"],
        ["Back", "Return to editing without saving.", "multisig"]
      ]
    }
  ]
});
