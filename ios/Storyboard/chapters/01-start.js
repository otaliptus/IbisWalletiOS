chapter({
  id: "start",
  title: "Getting started",
  intro: "Choose your preferences, open a wallet and learn your way around.",
  screens: [
    {
      id: "welcome", title: "Welcome",
      via: "First launch → Welcome to Ibis Wallet",
      images: ["test-welcome", "test-spanish", "test-portuguese", "test-german", "test-chinese"],
      views: ["IbisRootView", "WelcomeView", "AppearanceOptions"],
      note: "The wallet starts offline. Each service needs a separate choice before it connects.",
      options: [
        ["Language", "Choose English, Spanish, Brazilian Portuguese, Russian, French, German, Japanese, Simplified Chinese or Indonesian. The welcome page updates immediately."],
        ["Theme", "Choose Dark for navy surfaces or AMOLED for black surfaces."],
        ["Date format", "Choose month/day/year, day/month/year, a written month or year/month/day. The menu shows examples."],
        ["Typeface", "Use the system face, Atkinson Hyperlegible or Open Runde."],
        ["Check GitHub for app updates", "Allow automatic release checks. You can also check manually later.", "about"],
        ["Continue", "Save these choices and open the wallet area.", "empty"]
      ]
    },
    {
      id: "empty", title: "No wallet",
      via: "Welcome → Continue, or remove the last wallet",
      images: ["test-empty"],
      views: ["WalletHome", "NodeImportButton"],
      options: [
        ["Generate Wallet", "Create a new Bitcoin wallet with 12 or 24 words.", "generate"],
        ["Import Wallet", "Restore from words, a key, a descriptor or a watch-only address.", "import"],
        ["Lightning node", "Add a remote LND, Core Lightning or Nostr Wallet Connect account.", "node-setup"],
        ["Options", "Restore a backup or use tools that work without a wallet.", "drawer"],
        ["Wallet menu", "Choose Manage Wallets to set up a multisig policy.", "manage"]
      ]
    },
    {
      id: "home", title: "Wallet home",
      via: "Choose a wallet → Balance",
      images: ["test-home", "test-funded", "test-large-balance"],
      views: ["WalletHome", "BalanceView", "WalletTabs", "NetworkTabs"],
      options: [
        ["Options", "Open the drawer at the top left.", "drawer"],
        ["Wallet name", "Switch wallets or open wallet management.", "switch"],
        ["Eye", "Mask balances and sensitive receive information.", "privacy"],
        ["Network tabs", "Appear when a wallet has multiple networks. Pick Bitcoin, Liquid, Lightning, Spark or Ark where available.", "layers"],
        ["Balance", "Check the selected asset, connection status and recent activity.", "balance"],
        ["Receive", "Show a receive address or prepare a request on the active network.", "receive"],
        ["Send", "Prepare a payment. Switching bottom tabs preserves the draft on that network.", "send"],
        ["Update available", "Open the release information when an update has been detected.", "about"]
      ]
    },
    {
      id: "drawer", title: "Options drawer",
      via: "Wallet home → Menu in the upper left",
      images: ["drawer"],
      views: ["DrawerView", "MenuRow"],
      options: [
        ["Manage Wallets", "Select, add, edit or reorder wallets.", "manage"],
        ["Server Settings", "Open connection settings for the selected network or provider.", "servers"],
        ["Layer 2 Options", "Choose additional networks and configure SideSwap.", "layers"],
        ["Settings", "Adjust appearance, transactions, connectivity and services.", "settings"],
        ["Security", "Set app and spending protection, privacy and emergency access.", "security"],
        ["Backup / Restore", "Export or restore selected wallets, labels and settings.", "backup"],
        ["Tools", "Use offline signing, manual broadcast, messages, sweep, decoder and checksum tools.", "tools"],
        ["About", "See the version, release controls and project details.", "about"],
        ["Lock", "Appears with an app PIN, biometrics or calculator cloak. Closes the current session.", "lock"],
        ["Close or tap outside", "Return to the screen behind the drawer.", "home"]
      ]
    },
    {
      id: "switch", title: "Switch wallets and networks",
      via: "Wallet home → Wallet name or network tabs",
      images: ["ark-balance", "ark-balance-2", "test-large-send", "test-landscape"],
      views: ["WalletTabs", "NetworkTabs", "AdaptiveRow"],
      note: "Changing wallets or networks can clear unsent drafts. Swipes are disabled during spending, an access challenge or an open drawer.",
      options: [
        ["Wallet name → Wallet", "Select the wallet by name. A locked wallet requires its own PIN.", "wallet-locked"],
        ["Wallet name → Manage Wallets", "Open the ordered wallet list.", "manage"],
        ["Swipe between", "Choose Disabled, Send and receive, Wallets or Layers. A swipe at the Receive edge can open the drawer in tab mode.", "appearance"],
        ["Bitcoin", "Open the local Bitcoin wallet, or the on-chain side of a compatible node.", "balance"],
        ["Liquid", "Select L-BTC or another Liquid asset.", "liquid"],
        ["Lightning", "Open your node’s Lightning balance and invoices.", "node"],
        ["Spark", "Open Spark payments, deposits and tokens.", "spark"],
        ["Ark", "Open Ark funds, VTXOs and recovery.", "ark"]
      ]
    },
    {
      id: "privacy", title: "Privacy mode",
      via: "Wallet home → Eye, or Settings → Appearance → Privacy mode",
      images: ["hidden", "hidden-2"],
      views: ["WalletHome", "BalanceView"],
      note: "The eye controls display privacy. The app can still show amounts that must be checked during payment review. iOS permits foreground screenshots.",
      options: [
        ["Hide", "Mask balance values and hide supported receive QR codes and addresses."],
        ["Show", "Tap the eye again to restore normal display.", "home"],
        ["App switcher", "Ibis covers its content while inactive. Configure locking separately.", "security"]
      ]
    },
    {
      id: "disabled", title: "Network disabled",
      via: "Open a provider-only wallet with that provider hidden",
      images: ["node-disabled"],
      views: ["WalletHome", "LayerOptions"],
      options: [
        ["Layer 2 Options", "Open Networks for all wallets and enable the provider to restore access.", "layers"],
        ["Choose another wallet", "Return to a wallet with an available network.", "switch"]
      ]
    },
    {
      id: "launch", title: "Reopen the app",
      via: "Launch or return from the background",
      views: ["IbisRootView"],
      options: [
        ["Starting", "Wait for local storage to open. No payment is submitted by opening the app."],
        ["Retry", "If the profile cannot be opened, try loading it again. The existing profile is kept."],
        ["Calculator", "Cloak Mode opens a working calculator before the regular access policy.", "calculator"],
        ["Unlock", "Use the configured app PIN or biometrics when required.", "lock"],
        ["Continue automatically", "With the profile already open, return to its wallet list or active wallet.", "home"],
        ["Ibis Wallet → OK", "Dismiss a reported error and review the current state before retrying an action."]
      ]
    }
  ]
});
