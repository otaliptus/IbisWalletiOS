chapter({
  id: "wallets",
  title: "Wallet management",
  intro: "Organize wallets, verify their public details and move labels or backups.",
  screens: [
    {
      id: "manage", title: "Manage Wallets",
      via: "Options or wallet name → Manage Wallets",
      images: ["manage-many", "manage"], views: ["ManageView"],
      options: [
        ["Select wallet", "Tap a name to make it current. The checkmark identifies the selected wallet.", "home"],
        ["Sliders or lock", "Open that wallet’s settings. A locked wallet asks for its own PIN first.", "edit"],
        ["Reorder", "With multiple wallets, use the up and down arrows. Each move is saved. The first and last positions limit movement. Tap Done to leave reordering."],
        ["Generate Wallet", "Create a fresh wallet.", "generate"],
        ["Lightning node", "Configure a remote node.", "node-setup"],
        ["Multisig", "Create or import a quorum.", "multisig"],
        ["Import Wallet", "Restore from existing wallet material.", "import"]
      ]
    },
    {
      id: "edit", title: "Wallet settings",
      via: "Manage Wallets → Sliders beside a wallet",
      images: ["edit-wallet", "edit-wallet-2"], views: ["WalletSettingsView", "BirthdayField"],
      options: [
        ["Wallet name", "Rename this wallet. Keep the name distinct from every other wallet, including differences in capitalization."],
        ["Gap limit", "For non-node wallets enter a whole number from 1 to 5,000. Saving a new gap reopens the active wallet."],
        ["Birthday height", "For Bitcoin wallets, enter a positive height at or below the known Bitcoin chain tip. Leave blank to clear it. An invalid entry disables Save."],
        ["Address type and derivation path", "On a BIP39 wallet choose Legacy, Nested SegWit, SegWit or Taproot. The type supplies a default path. Review any change before saving.", "change-account"],
        ["Master fingerprint", "An extended-key wallet can update the origin fingerprint. Its account path is displayed for reference."],
        ["Save", "Validate the edits and commit them. Stale or conflicting edits are rejected."],
        ["Key material", "Authenticate to inspect the available public information and private disclosures for a non-node wallet.", "keys"],
        ["Sign Message", "Only compatible sources offer message signing.", "sign-message"],
        ["Labels", "Export or merge labels for this wallet.", "labels"],
        ["Silent Payments start block", "For a seed wallet, choose where scanning starts.", "silent-start"],
        ["Full sync", "Rescan the active Bitcoin wallet while online, or open server settings. The last sync time appears when known.", "servers"],
        ["Wallet PIN", "Set, lock or remove this individual wallet’s PIN.", "wallet-pin"],
        ["Delete wallet", "Check the recovery warning and any unsettled exit state.", "delete-wallet"]
      ]
    },
    {
      id: "change-account", title: "Change derivation path",
      via: "Wallet settings → Change the account → Save",
      images: ["test-change-account"], views: ["WalletSettingsView"],
      note: "A new path can show a different set of addresses and balance. Record the original path before switching.",
      options: [
        ["Blocked change", "Resolve open Payjoin sessions, unfinished swaps, pending funding, signing or exit work first."],
        ["Cancel", "Leave the account unchanged.", "edit"],
        ["Continue", "Approve the change. The wallet resets its chain snapshot and retains each account’s receive position. Updating only a fingerprint keeps the addresses."],
        ["Full sync", "Rescan the selected account to retrieve its history.", "servers"]
      ]
    },
    {
      id: "keys", title: "Key material",
      via: "Wallet settings → Key material → Authenticate",
      images: ["public-info", "public-info-2"], views: ["KeyMaterialView", "CopyText", "VerbatimText"],
      note: "Only public information from a disposable wallet is shown here. Public keys and descriptors can reveal wallet activity.",
      options: [
        ["Extended public key", "Where available, inspect and copy the master fingerprint, derivation path or xpub. Tap its QR for a larger view.", "qr"],
        ["Descriptor → Export", "Inspect receive and change descriptors and save them in descriptor.txt.", "files"],
        ["Multisig", "Inspect the public quorum configuration and export formats.", "multi-export"],
        ["Bitcoin address", "For a single watched address, copy it or display its QR."],
        ["Show / Hide", "For signing wallets or Liquid descriptors, reveal the relevant private information. Leaving the active scene conceals it again.", "secret-info"]
      ]
    },
    {
      id: "secret-info", title: "Private information",
      via: "Key material → Show",
      views: ["KeyMaterialView", "WordGrid"],
      note: "Private values and recovery QR codes are omitted. Use Hide before leaving the screen.",
      options: [
        ["Seed phrase", "Read the numbered recovery words. A saved passphrase appears separately when present."],
        ["SeedQR", "For a compatible BIP39 mnemonic, expand to display the recovery QR."],
        ["Private key", "A private extended key or WIF wallet can show the key as text and QR."],
        ["Local cosigner", "A signing descriptor can show its locally stored cosigner material."],
        ["Liquid descriptor", "Reveal the confidential descriptor and its QR."],
        ["Hide", "Return to the public information.", "keys"]
      ]
    },
    {
      id: "multi-export", title: "Wallet configuration",
      via: "Multisig review or Key material → Multisig",
      images: ["test-multisig-policy"], views: ["MultisigExportControls"],
      options: [
        ["Addresses", "Copy the first three receive addresses and first change address for verification."],
        ["Descriptor", "Copy the descriptor pair or export descriptors.txt."],
        ["BIP 389", "Copy or show the multipath descriptor as a QR, or export multipath.txt."],
        ["BSMS", "Copy the setup, show its QR or use Save BSMS to write wallet.bsms."],
        ["Save Caravan", "Export caravan.json for a supported sorted legacy or SegWit policy. Taproot and unsorted policies show an explanation instead."]
      ]
    },
    {
      id: "wallet-pin", title: "Wallet PIN",
      via: "Wallet settings → Wallet PIN",
      images: ["wallet-pin"], views: ["PINEditor", "WalletSettingsView"],
      options: [
        ["New PIN and Confirm PIN", "Enter the same 4 to 12 digits twice. A mismatch prevents saving."],
        ["Save", "Apply the PIN to this wallet and close access to it.", "wallet-locked"],
        ["Lock wallet", "Forget the unlocked state for just this wallet.", "wallet-locked"],
        ["Remove wallet PIN", "Verify the current individual PIN before removing it.", "challenge"]
      ]
    },
    {
      id: "wallet-locked", title: "Locked wallet",
      via: "Choose a protected wallet or relaunch the app",
      images: ["test-locked-wallet"], views: ["WalletHome", "ChallengeView"],
      options: [
        ["Unlock wallet", "Enter that wallet’s PIN to open its balance and controls.", "challenge"],
        ["Retry or Cancel", "An incorrect PIN leaves this wallet closed. Cancel returns to the locked screen."],
        ["Wallet name", "Choose another wallet without revealing the locked wallet’s contents.", "switch"]
      ]
    },
    {
      id: "delete-wallet", title: "Delete wallet",
      via: "Wallet settings → Delete wallet",
      images: ["test-delete-wallet", "test-delete-watch"], views: ["WalletSettingsView"],
      note: "Deleting a wallet removes its local keys, labels and history. Ark activity can require a separate current database backup.",
      options: [
        ["Review exit state", "Unsettled, claimable or unverified Ark exit state can prevent removal. Check recovery and any unavailable on-chain wallet first.", "ark-exit"],
        ["Confirm removal or I understand this cannot be undone", "Check the box for the named wallet to enable Delete. Signing wallets require an acknowledgment that removal is irreversible."],
        ["Cancel", "Keep the wallet and its data. Closing the sheet clears the checkmark.", "edit"],
        ["Delete", "After the warning and authorization, remove this wallet. Removing the last one returns to No wallet.", "empty"]
      ]
    },
    {
      id: "labels", title: "Labels",
      via: "Wallet settings → Labels",
      images: ["labels", "labels-2", "test-label-export"], views: ["LabelTransferView", "LabelEditor"],
      options: [
        ["Scope", "Choose All, Bitcoin, Liquid, Lightning, Spark or Ark. Counts combine transaction and address labels for each network."],
        ["Export", "Save the selected BIP 329 records to Ibis-labels.jsonl. An empty scope reports No labels.", "files"],
        ["Show QR or Hide QR", "Display the selected records in a single or multipart code. Large exports may require a file.", "qr"],
        ["Choose file or Scan QR", "Open a file up to 16 MiB, scan a code or read an image.", "scan"],
        ["BIP 329 or CSV", "Paste text, then use Done to close the keyboard. Changing the text or scope clears an earlier preview."],
        ["Preview", "Check the imported and skipped counts. Without an explicit network, unscoped entries default to Bitcoin."],
        ["Apply freeze and unfreeze changes", "This optional switch appears for relevant Bitcoin output records when the scope is All or Bitcoin."],
        ["Import", "Apply valid records and replace matching labels. Import stays disabled when there is nothing to apply."]
      ]
    },
    {
      id: "backup", title: "Export a backup",
      via: "Options → Backup / Restore → Backup",
      images: ["backup", "backup-2"], views: ["BackupView"],
      note: "The portable backup excludes PINs, biometric settings and the Ark database. Keep any provider recovery files separately.",
      options: [
        ["Wallets and Labels", "Select each wallet and optionally its labels. Use Unlock to include on a protected wallet.", "wallet-locked"],
        ["App settings and Server settings", "Include either group independently, even without selecting a wallet."],
        ["Encrypt backup", "On by default. Enter a matching password and confirmation of at least eight characters. Keep the password separately."],
        ["Unencrypted export", "Turning encryption off shows a warning because the file can expose wallet secrets."],
        ["Export backup", "Review counts and settings, then Cancel or Continue. Authenticate and choose a destination in Files.", "files"],
        ["Restore", "Switch to the import side of this screen.", "restore"]
      ]
    },
    {
      id: "restore", title: "Restore a backup",
      via: "Options → Backup / Restore → Restore",
      images: ["test-restore"], views: ["BackupView", "RestoredNodeReview"],
      note: "Existing wallets are kept. Compare restored servers and node details before connecting. Unsupported or damaged entries are counted separately.",
      options: [
        ["Choose file", "Select a compatible backup up to 16 MiB. For encrypted files enter the exact backup password and use Preview."],
        ["Wallets", "Select the wallets to restore and include available labels if desired."],
        ["Restore labels only", "For an existing matching wallet, merge the selected labels. Unlock it first if required. Existing credentials stay in place."],
        ["App settings and Server settings", "Restore each group only if it is present in the file."],
        ["Restore → Continue", "Review the summary, authenticate and apply the selection. Cancel keeps the current profile."],
        ["Restored node", "Review a newly restored connection before enabling it.", "node-server"],
        ["Ark database", "Restore Ark’s own database from its separate backup.", "ark-backup"]
      ]
    }
  ]
});
