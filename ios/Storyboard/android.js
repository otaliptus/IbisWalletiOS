"use strict";

// Screen.kt routes sometimes serve several networks or open a nested flow.
// Keep the main entry first, followed by its alternatives on iOS.
const androidScreens = {
  Receive: ["receive", "liquid-receive", "node-receive", "node-bitcoin", "spark-receive", "ark-receive"],
  Balance: ["balance", "liquid", "node", "node-bitcoin", "spark", "ark"],
  Send: ["send", "liquid-send", "node-send", "node-withdraw", "spark-send", "ark-send"],
  ManageWallets: ["manage", "edit", "keys", "wallet-pin", "delete-wallet", "labels", "silent-start"],
  ImportWallet: ["import", "import-seed", "import-electrum", "import-descriptor", "import-account", "wif", "watch", "import-liquid"],
  MultisigImportWizard: ["multi-import", "cosigner", "multi-review"],
  MultisigGenerateWizard: ["multisig", "cosigner", "multi-review"],
  ChecksumHelper: ["checksum"],
  GenerateWallet: ["generate", "record-seed"],
  ElectrumConfig: ["servers", "server-editor", "certificate"],
  Settings: ["settings", "appearance", "transactions", "connectivity", "external", "market", "explorer", "payjoin-settings"],
  Layer2Options: ["layers", "liquid-settings", "spark-server", "ark-server"],
  Security: ["security", "app-pin", "biometrics", "spend-pin", "duress", "wipe", "calculator", "clipboard"],
  About: ["about", "donate"],
  BackupRestore: ["backup", "restore"],
  Tools: ["tools"],
  SignMessage: ["sign-message"],
  VerifyMessage: ["verify-message"],
  Decoder: ["decoder"],
  AllAddresses: ["addresses", "address-detail", "liquid-addresses", "node-outputs"],
  AllUtxos: ["coins", "node-outputs"],
  PsbtExport: ["psbt", "paste-signed"],
  SignTransaction: ["signer", "paste-signed"],
  LiquidPsetExport: ["liquid-review"],
  SweepPrivateKey: ["sweep"],
  BroadcastTransaction: ["broadcast", "confirm-broadcast"],
  LiquidServerConfig: ["servers", "server-editor"],
  Layer2Center: ["swap", "spark-transfer", "ark-transfer", "channels"],
  Swap: ["swap", "swap-review", "swap-history"],
  SparkTransfer: ["spark-transfer", "spark-retry", "spark-withdraw"],
  SparkExit: ["spark-exit", "spark-prepare", "spark-plan"],
  ArkTransfer: ["ark-transfer", "ark-board-retry", "ark-withdraw", "ark-deposit-withdraw"],
  ArkLifecycle: ["ark-coins", "ark-recovery", "ark-backup", "ark-restore", "ark-exit", "ark-claim"],
  LightningNodeConnection: ["node-setup", "node-server", "node-restore"],
  LightningNodeChannels: ["channels", "connect-peer", "disconnect-peer", "open-channel", "channel-editor"]
};

const androidRoute = name => name.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase();
for (const [name, ids] of Object.entries(androidScreens)) {
  for (const id of ids) {
    const screen = book.index.get(id);
    if (!screen) throw new Error("Missing screen " + id + " for Android " + name);
    screen.android ??= [];
    screen.android.push(name);
  }
}
