chapter({
  id: "preferences",
  title: "Settings & connections",
  intro: "Choose how Ibis looks, which coins it can spend and which services it can contact.",
  screens: [
    {
      id: "settings", title: "Settings",
      via: "Options → Settings",
      images: ["settings"], views: ["PreferencesView", "SettingsCard", "Page", "Panel", "MenuRow", "Hint"],
      note: "Select a heading to expand or collapse its controls. More than one section can stay open.",
      options: [
        ["Appearance", "Change language, theme, display units, swiping, masking and animated QR preferences.", "appearance"],
        ["Transactions", "Choose spending policy, dust protection and Payjoin settings.", "transactions"],
        ["Connectivity", "Set notifications, background sync and compatible NFC tag access.", "connectivity"],
        ["External Services", "Manage servers, fees, fiat conversions and explorers.", "external"]
      ]
    },
    {
      id: "appearance", title: "Appearance & gestures",
      via: "Settings → Appearance",
      images: ["settings-appearance", "settings-appearance-2", "test-large-entry", "test-landscape"],
      views: ["PreferencesView", "AppearanceOptions", "LabeledPicker", "AdaptiveRow"],
      options: [
        ["Language", "Select English, Spanish, Brazilian Portuguese, Russian, French, German, Japanese, Simplified Chinese or Indonesian."],
        ["Theme", "Choose Dark or AMOLED."],
        ["Date format", "Choose month first, day first, written month or year first using the displayed examples."],
        ["Typeface", "Choose System, Atkinson Hyperlegible or Open Runde."],
        ["Swipe between", "Choose Disabled, Send and receive, Wallets or Layers. Tabs remain available for direct selection.", "home"],
        ["Privacy mode", "Mask values across the wallet. The home eye controls the same preference.", "privacy"],
        ["Bitcoin and Layer 2", "Choose sats or BTC independently for each set of payment screens.", "amount"],
        ["Density", "Choose Low, Medium or High data density for animated QR codes.", "animated"],
        ["Brightness", "Use the QR brightness slider from one fifth to full brightness in five-point steps.", "qr"]
      ]
    },
    {
      id: "transactions", title: "Transaction preferences",
      via: "Settings → Transactions",
      images: ["settings-transactions", "settings-transactions-2", "test-dust"], views: ["PreferencesView", "DustThresholdPicker"],
      options: [
        ["Spend Unconfirmed", "Allow eligible unconfirmed coins. Turning this off restricts selection to confirmed outputs."],
        ["RBF by default", "Default eligible Bitcoin payments to replaceable so a later fee increase is possible.", "speed-up"],
        ["Require coin control", "Require explicit output selection before creating a supported transaction.", "coins"],
        ["Consolidate change", "Prefer change outputs and include other available coins if needed to cover the payment and fees."],
        ["Dust protection", "Keep small outputs below the configured threshold out of normal coin selection."],
        ["Dust threshold", "Choose 500 or 1,000 sats, or Custom. Enter 1 to 10,000 sats and Save. Invalid entries leave Save unavailable."],
        ["Payjoin", "Configure private payment sessions and routing.", "payjoin-settings"]
      ]
    },
    {
      id: "connectivity", title: "Connectivity & notifications",
      via: "Settings → Connectivity",
      images: ["settings-connectivity", "settings-connectivity-2"], views: ["PreferencesView"],
      options: [
        ["Wallet Notifications", "Allow private incoming payment alerts during sync. Individually locked wallets are excluded. The switch is hidden in decoy and calculator modes."],
        ["Notification permission", "Respond to the iOS prompt if shown. Access depends on the system’s permission setting."],
        ["Background Connectivity", "Allow an in-progress sync to finish after leaving the app. iOS limits background time and locking disconnects the wallet."],
        ["Read and write NFC tags", "Enable supported tag exchanges. Devices without NFC show an unavailable control.", "nfc"]
      ]
    },
    {
      id: "external", title: "External Services",
      via: "Settings → External Services",
      images: ["settings-external-services", "settings-external-services-2"], views: ["PreferencesView", "MarketOptionsView", "ExplorerOptions"],
      options: [
        ["Server Settings", "Choose a network, endpoint and route.", "servers"],
        ["Fees", "Select how Bitcoin fee estimates are obtained.", "market"],
        ["Fiat", "Choose the price source, currency and optional historical values.", "market"],
        ["Block explorer", "Configure the Bitcoin explorer. Other supported networks have their own selector.", "explorer"]
      ]
    },
    {
      id: "servers", title: "Electrum servers",
      via: "Options → Server Settings, or Settings → External Services",
      images: ["servers", "servers-2", "liquid-server", "liquid-server-2"], views: ["ServerSettings"],
      note: "The active network can connect and sync. Selecting a server for another network saves that choice for later.",
      options: [
        ["Bitcoin or Liquid", "Switch server lists. Node, Spark and Ark wallets also have dedicated connection controls."],
        ["Status and Disconnect", "Check the active connection or interrupt a connection in progress."],
        ["Use Tor", "Change the network’s default route. A change disconnects the matching active session. Onion hosts always require Tor."],
        ["Full sync", "Request a fresh scan while connected."],
        ["Electrum Servers", "Choose an entry by name, host, port, TLS or TCP and Tor status. The selected entry has a checkmark."],
        ["Edit or Add server", "Modify a saved endpoint or create another.", "server-editor"],
        ["Switch servers automatically", "Allow fallback after a failed sync. Other saved servers may see wallet activity. Routing and TLS requirements still apply."],
        ["Block explorer", "Configure this network’s explorer.", "explorer"],
        ["Fees and Fiat", "Configure price sources and Bitcoin fee estimates.", "market"]
      ]
    },
    {
      id: "server-editor", title: "Add, edit or test a server",
      via: "Electrum Servers → Add server or Edit",
      images: ["server-editor"], views: ["ServerEditor"],
      options: [
        ["Name, Host and Port", "Name the endpoint and enter the connection details. New entries start at port 50002 for Bitcoin and 995 for Liquid."],
        ["Scan", "Read a server string, including a port when supplied.", "scan"],
        ["TLS", "Choose a TLS connection. Expand TLS certificate to inspect a saved fingerprint for the same endpoint.", "certificate"],
        ["Use Tor", "Route this server through Tor. An onion address fixes this choice."],
        ["Test connection", "Check connectivity and block height or inspect a changed certificate or connection failure. Cancel stops the test. Editing fields clears its result."],
        ["Save", "Validate the host and port and update the server list.", "servers"],
        ["Delete server", "Remove an existing entry from this network’s saved list."],
        ["Cancel", "Dismiss the editor without saving."]
      ]
    },
    {
      id: "certificate", title: "Review a TLS certificate",
      via: "Connect → TLS certificate",
      images: ["certificate"], views: ["ElectrumTrustView"],
      options: [
        ["Endpoint", "Check network, host, port and Tor status."],
        ["SHA-256", "Copy and verify the displayed fingerprint with the server operator. A changed certificate also shows the previous fingerprint."],
        ["Trust and connect", "Accept this certificate for the endpoint. Replacement requires an additional confirmation.", "servers"],
        ["Cancel", "Decline the connection without replacing the saved trust decision."]
      ]
    },
    {
      id: "market", title: "Fees, fiat & historical prices",
      via: "External Services or connection settings → Fees and Fiat",
      images: ["test-prices", "settings-external-services-2"], views: ["MarketOptionsView", "ServiceURLHint"],
      note: "The selected price provider receives the currency choice. Prices refresh during sync.",
      options: [
        ["Fee source", "Choose Disabled, Electrum server, mempool.space, rbitcoin.space, their Tor variants or Custom."],
        ["Custom fee server", "Supply the base URL of a mempool-compatible fee API. The field accepts HTTPS, onion and supported loopback endpoints."],
        ["Fast, Medium and Slow", "Check the current Bitcoin fee estimates in sat/vB or the unavailable notice."],
        ["Price source", "Choose Disabled, mempool.space, mempool.space over Tor, CoinGecko or Yadio."],
        ["Currency", "Select a supported currency by code and name. The list depends on the source. The panel displays its value for one BTC."],
        ["Historical transaction values", "For mempool.space or Yadio, load price history in bulk. Yadio covers the last 365 days. Earlier dates use the oldest available value."],
        ["Refresh prices and fees", "Request an update while online. Price, history and fee failures have separate notices."]
      ]
    },
    {
      id: "explorer", title: "Block explorers",
      via: "Server settings → Block explorer, or an address or transaction → View in explorer",
      images: ["servers-2", "liquid-server-2"], views: ["ExplorerOptions", "ExplorerLink", "ServiceURLHint"],
      options: [
        ["Bitcoin", "Choose Disabled, mempool.space, its Tor mirror or Custom."],
        ["Liquid", "Choose Disabled, liquid.network, its Tor mirror, Blockstream or Custom."],
        ["Ark", "Choose Disabled, rbitcoin.space, its Tor mirror or Custom."],
        ["Block explorer URL", "Enter an HTTPS, onion or supported loopback base URL for a custom provider."],
        ["View in explorer", "Check the full URL before disclosing the address or transaction ID. Disabled explorers omit the link.", "explorer-page"]
      ]
    },
    {
      id: "explorer-page", title: "Open an explorer link",
      via: "View in explorer → Open explorer?",
      views: ["ExplorerLink", "ExplorerPage", "ExplorerWebView"],
      options: [
        ["Open or Open via Tor", "Approve contacting the shown destination. The sheet reports Loading or Connecting to Tor."],
        ["Copy link", "Copy the URL without contacting the explorer."],
        ["Cancel", "Dismiss the confirmation and remain on the wallet screen."],
        ["Retry", "Try loading again after the error notice."],
        ["Close", "Dismiss the in-app browser and return to Ibis."]
      ]
    },
    {
      id: "about", title: "About & app updates",
      via: "Options → About",
      images: ["about", "about-2"], views: ["AboutView", "UpdateOptions"],
      options: [
        ["About", "Read the project name, license, author and components. Copy the project link."],
        ["Donate", "Open the project’s donation address and QR code.", "donate"],
        ["Installed version", "Check the current version. Update controls are omitted from the decoy session."],
        ["Check GitHub for app updates", "Allow automatic checks for a newer iOS release."],
        ["Check now", "Request a manual check and see whether the app is current, an update is available or the check failed."],
        ["Available version and Release notes", "Read the reported tag and expand the release notes when supplied."],
        ["View release on GitHub", "Open the project release in the in-app browser.", "explorer-page"],
        ["Dismiss update", "Acknowledge this release to clear its notice."]
      ]
    },
    {
      id: "donate", title: "Donate",
      via: "Options → About → Donate",
      images: ["test-donation"], views: ["AboutView", "QRCodeView"],
      note: "This QR contains the project’s real Bitcoin donation address, as on Android. For a test, inspect the dialog and choose Close without sending funds.",
      options: [
        ["QR Code", "Tap to enlarge. Close the enlarged QR to return to the dialog."],
        ["Copy", "Tap the address or hold the QR to copy the address without the bitcoin prefix."],
        ["Close", "Dismiss without preparing a payment.", "about"],
        ["Donate", "Open the payment request, choose an eligible network and enter the amount yourself. Review and confirm before sending.", "payment-link"]
      ]
    }
  ]
});
