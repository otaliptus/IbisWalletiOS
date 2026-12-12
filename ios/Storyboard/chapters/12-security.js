chapter({
  id: "access",
  title: "Security & access",
  intro: "Separate app access, individual wallet locks, spending approval, emergency settings and clipboard privacy.",
  screens: [
    {
      id: "security", title: "Security",
      via: "Options → Security",
      images: ["security", "security-2", "test-lock-settings"], views: ["SecurityView"],
      note: "The active session determines which controls appear. The decoy session omits owner-only settings.",
      options: [
        ["App PIN", "Set, change or remove the app unlock PIN.", "app-pin"],
        ["Randomize PIN pad", "Shuffle the digits for unlock and PIN confirmation. PIN setup still uses the normal fields.", "lock"],
        ["Biometrics", "Use the device authentication prompt. Without a PIN, a change to enrolled biometrics can prevent access.", "biometrics"],
        ["Lock timing", "Choose Disabled, When minimized, On device lock, After 1 minute or After 5 minutes. This appears with app PIN, biometrics or calculator protection."],
        ["Spending", "Choose a separate spending PIN or biometric confirmation.", "spend-pin"],
        ["Emergency access", "Use an app PIN or biometrics to set up a separate duress wallet. Wipe PIN and automatic erasure require an app PIN.", "duress"],
        ["Calculator PIN", "Configure the calculator screen and alternate app icon.", "calculator"],
        ["Clear Clipboard", "Choose when Ibis clears its own copied content.", "clipboard"],
        ["Lock", "Close the current session and disconnect. The configured access screen appears.", "lock"]
      ]
    },
    {
      id: "app-pin", title: "Set or remove the app PIN",
      via: "Security → App lock → App PIN",
      images: ["app-pin", "test-large-entry"], views: ["PINEditor", "Field", "SecretInput"],
      options: [
        ["New PIN", "Enter 4 to 12 digits. Authorize changes to an existing PIN first.", "challenge"],
        ["Confirm PIN", "Repeat the digits. A mismatch leaves Save disabled."],
        ["Save", "Apply the PIN to app unlock. Keep the separate wallet recovery information available."],
        ["Remove", "Disable the wipe PIN and auto-wipe first. To keep duress access, enable biometrics before removing the app PIN. Confirm Remove PIN and authorize the change."],
        ["Wallet PIN", "To lock one wallet independently, use that wallet’s settings.", "wallet-pin"]
      ]
    },
    {
      id: "lock", title: "Unlock Ibis",
      via: "Launch or return after the selected lock event",
      images: ["test-lock", "test-shuffled", "test-spanish-lock"], views: ["UnlockView", "PINPad", "SecretInput"],
      options: [
        ["Enter PIN", "Enter the configured app PIN using the number keyboard or shuffled keypad."],
        ["Backspace or Clear", "On the shuffled pad, erase the last digit or clear the entry."],
        ["Unlock", "Submit the entered PIN. The app restores the session associated with it.", "home"],
        ["Incorrect PIN", "A failed attempt shows an error. Repeated failures can delay further attempts. A configured auto-wipe limit applies here.", "wipe"],
        ["Biometrics", "With duress enabled, press C on the PIN pad to clear the input and request biometric unlock. Otherwise use the Biometrics button.", "biometrics"],
        ["Calculator", "Cloak Mode presents its calculator before regular unlock.", "calculator"]
      ]
    },
    {
      id: "challenge", title: "Confirm a protected action",
      via: "A protected setting, wallet, export, signature or payment → PIN prompt",
      images: ["challenge"], views: ["ChallengeView", "PINPad", "Field", "SecretInput"],
      options: [
        ["Prompt title", "Check which PIN is requested. The app, individual wallet and spending PINs have different roles."],
        ["Enter PIN", "Use the secure field or shuffled pad. Backspace removes one digit and Clear empties the pad."],
        ["Confirm", "Continue the original action only after the current request succeeds. The prompt clears a failed entry."],
        ["Incorrect PIN", "Try again when allowed. In-session failures have a separate delay from lock-screen auto-wipe."],
        ["Cancel", "Close the request without performing the protected action."]
      ]
    },
    {
      id: "biometrics", title: "Biometric authorization",
      via: "Security → Biometrics, or Confirm spending with biometrics",
      images: ["biometric-security", "biometric-security-2"], views: ["SecurityView", "UnlockView"],
      note: "This example has biometrics and a duress PIN enabled with no app PIN. iOS presents the authentication prompt on an enrolled device.",
      options: [
        ["Enable", "Review the recovery warning if there is no app PIN and verify the device’s enrolled biometrics."],
        ["Unlock", "With duress enabled, press C on the PIN pad to request biometric unlock. Otherwise use the Biometrics button. A configured app PIN still works.", "lock"],
        ["Confirm spending", "Enable the separate spending switch to replace the spending PIN with biometric approval.", "spend-pin"],
        ["Cancel or decline", "Stop the request without authorizing the protected operation."],
        ["Disable", "If biometrics are the only owner unlock and a duress wallet exists, add an app PIN or remove duress first. Then authorize the change."]
      ]
    },
    {
      id: "spend-pin", title: "Spending protection",
      via: "Security → Spending",
      images: ["spend-pin"], views: ["PINEditor", "SecurityView"],
      options: [
        ["Spend PIN", "Set and confirm a 4 to 12 digit PIN for signing and spending."],
        ["Save", "Enable the PIN for spending approvals.", "challenge"],
        ["Remove", "Verify current spending protection before removing the PIN."],
        ["Confirm spending with biometrics", "Verify the current method and complete the biometric prompt. Enabling this replaces the spending PIN.", "biometrics"],
        ["Ark automatic actions", "Spending protection requires manual approval for Ark refresh and boarding.", "ark-server"]
      ]
    },
    {
      id: "duress", title: "Duress wallet & PIN",
      via: "Security → Emergency access → Duress PIN",
      images: ["biometric-setup", "biometric-duress", "duress-setup", "test-duress"], views: ["DuressSetupView", "PINEditor", "UnlockView"],
      note: "A current wallet and either biometrics or an app PIN are required. The duress PIN opens an independent list of wallets.",
      options: [
        ["Generate Wallet", "Prepare a new wallet for the separate session.", "generate"],
        ["Import Wallet", "Prepare an existing wallet for the separate session.", "import"],
        ["Duress PIN", "Enter and confirm a PIN distinct from the main and wipe PINs. Save finishes the separate setup."],
        ["Unlock", "Use the duress PIN on the regular lock screen to open the separate wallet list.", "lock"],
        ["C", "With biometrics and duress enabled, press C to clear the keypad and request biometric access to the primary wallet.", "biometrics"],
        ["Remove duress PIN", "Review the warning. Confirming deletes the separate wallets it opens."],
        ["Wipe PIN and Auto-wipe", "Review the separate erase controls.", "wipe"]
      ]
    },
    {
      id: "wipe", title: "Wipe PIN & auto-wipe",
      via: "Security → Emergency access",
      images: ["wipe-pin", "security-2"], views: ["PINEditor", "SecurityView"],
      note: "These settings can permanently erase all local wallet data. The guide contains no working erase control.",
      options: [
        ["Wipe PIN", "Set and confirm the special PIN. Review the erasure warning and select Enable or Cancel."],
        ["Lock screen or calculator", "Entering this PIN on the lock screen, or entering it in the calculator and pressing equals, erases local app data."],
        ["Remove", "Remove the wipe PIN after authorization."],
        ["Auto-wipe", "Choose Disabled, 1, 3, 5 or 10 incorrect unlock attempts."],
        ["Enable or Cancel", "Review the displayed attempt count before applying it. Auto-wipe counts incorrect lock-screen PINs."]
      ]
    },
    {
      id: "calculator", title: "Calculator & Cloak Mode",
      via: "Security → Calculator PIN, then lock or relaunch",
      images: ["calculator-pin", "test-calculator"], views: ["PINEditor", "CalculatorView"],
      options: [
        ["Calculator PIN", "Enter and confirm a separate PIN. With a wipe PIN configured, review the additional warning before enabling."],
        ["Alternate icon", "The calculator icon replaces the usual Home Screen icon where supported. The app’s name can remain visible in iOS settings."],
        ["Calculator keys", "Use digits, decimal point, sign change, percent, divide, multiply, subtract, add and equals. AC clears the display."],
        ["Open Ibis", "Enter the calculator PIN and press equals. The configured app access policy still applies.", "lock"],
        ["Wipe PIN warning", "If enabled, the wipe PIN followed by equals erases the app’s local data.", "wipe"],
        ["Remove", "Authorize removal of the calculator PIN to disable Cloak Mode."]
      ]
    },
    {
      id: "clipboard", title: "Clear Clipboard",
      via: "Security → Privacy → Clear Clipboard",
      images: ["test-clipboard"], views: ["SecurityView", "CopyText", "VerbatimText"],
      note: "Ibis checks that it still owns the copied value before clearing it. Automatic expiration also applies to copies.",
      options: [
        ["Disabled", "Skip event-triggered clearing."],
        ["On lock", "Clear Ibis content when the app locks."],
        ["On app close", "Clear on a termination notification. iOS can end a suspended app without sending one."],
        ["On lock and app close", "Use both the lock and close triggers."],
        ["When minimized", "Also clear as soon as the app enters the background."],
        ["Screenshots", "The app switcher uses a cover. Foreground screenshots can still capture visible private information.", "privacy"]
      ]
    }
  ]
});
