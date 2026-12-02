# TECHO5 Deck for macOS

TECHO5 Deck is a SwiftUI menu bar app for the [TECHO5 Deck agent](https://github.com/HuskerMinion/techo5/blob/main/docs/deck.md#computer-buttons). It runs on macOS 13 or later on Apple silicon and Intel.

## Install and open on macOS

1. Download the universal Mac ZIP from [GitHub Releases](https://github.com/aptonline/Techo5-Deck-Menu/releases/latest).
2. Unzip it and drag **TECHO5 Deck.app** into **Applications**. If the standalone Deck agent is running, stop it to free TCP port 4470. Then open **TECHO5 Deck.app**.
3. If macOS blocks the app because it can’t verify the developer, open **System Settings → Privacy & Security**. Scroll to **Security** and click **Open Anyway** next to the message about TECHO5 Deck.
4. Confirm that you want to open TECHO5 Deck and authenticate if prompted. Then click the grid icon in the menu bar.

The GitHub build uses ad hoc signing and ships without Apple notarisation. If **Open Anyway** is missing, try opening the app again and then return to **Privacy & Security**. The option is available for about an hour after the launch attempt. [Apple’s instructions for opening an app from an unidentified developer](https://support.apple.com/en-gb/guide/mac-help/mh40617/mac)

## First launch

1. Click the grid icon in the menu bar. The app downloads and verifies the agent from the official TECHO5 GitHub release on first launch.
2. In the menu, use **Show** or **Copy** next to **Pairing Key**. On your Echo Show's setup page, go to **Screen → Deck → Computers** to pair.
3. Allow local network access if macOS asks. For shortcuts and typing, follow the upstream [macOS permissions instructions](https://github.com/HuskerMinion/techo5/blob/main/docs/deck.md#macos). The menu links to Accessibility settings. In **Settings**, enable **Launch at Login** after moving the app to Applications if you want it to start with your Mac.

In the **Agent** row, choose **… → Check for Agent Updates** to install the newest stable GitHub release independently of the menu bar app. The version is shown below the status. The wrapper verifies the published SHA-256 before installing and restores the previous agent if the replacement fails to start.

The app uses the agent's standard settings directory, `~/Library/Application Support/TECHO5 Deck`. An existing pairing key and script list are reused. **Pairing Key → … → Generate New Key** invalidates existing pairings and requires confirmation.

## Deck Editor

Choose **Deck Editor…** from the menu bar to edit the Deck on an Echo Show. Enable **Remote API** on the Show or in Home Assistant and make a key under **Privacy → Remote API** on the Show’s setup page. Enter the Show’s local address (port 8181 by default) and the Remote API key. After the first successful connection, the editor saves the address and API key in a private local file readable only by your macOS account and reconnects automatically when opened. If you previously saved a connection in Keychain, use **Import from Keychain…** once, or enter the key again. To remove the saved connection, choose **Disconnect**, then **Forget Saved Connection**.

To add another computer, choose **Pair a Computer…**. On the Echo Show, enable **Setup page** under **Settings → Privacy**, then confirm its IP address in the dialog. Open the setup page and go to **Screen → Deck → Computers**. After pairing, click **Reload** in Deck Editor. Each **Open App** button has its own **Run on** computer selection.

Select a page and a grid slot to edit its action, label, icon, or color. **Open App** uses the display names reported by the selected paired computer. Use **Choose Icon…** to search and preview the bundled Material Design icons. Drag a button to an empty slot to move it, or onto another editable button to swap their positions. With the grid focused, use the arrow keys to select a slot, **Space** to pick up or drop a button, and **Escape** to cancel. Use **Save Page** to apply changes to the Show. **Press keys**, **Type text**, and **Run script** buttons stay locked in their current slots and pages containing them cannot be deleted from the editor. [TECHO5 remote API documentation](https://github.com/HuskerMinion/techo5/blob/main/docs/setup.md#the-deck-over-the-api)

**Export…** saves the current page draft as a JSON file named for the Echo Show and page. **Import…** loads a JSON page with the same grid size into the draft. Locked slots stay on the device. Review the result and choose **Save Page** to apply it.

## Menu bar app updates

Choose **Settings → Check for App Updates…** to compare your installed version with the latest published GitHub release. If the versions differ, your browser downloads the universal Mac ZIP. Unzip it and replace the app after quitting your running copy.

## Build in Xcode

Open `TECHO5 Deck.xcodeproj`, choose **My Mac**, and run the **TECHO5 Deck** scheme. The provided universal build is ad hoc signed for local testing. Use your Developer ID and notarization for distribution.

Run the signed API tests on macOS with:

```sh
xcrun swiftc Sources/DeckRemote.swift Tests/DeckRemoteTests.swift -o /tmp/deck-remote-tests
/tmp/deck-remote-tests
```

## Licence and credits

The macOS menu bar app is released under the [MIT License](LICENSE).

The Deck Editor bundles [Pictogrammers Material Design Icons](https://pictogrammers.com/library/mdi/) 7.4.47 under the Apache 2.0 license. The bundled icon files include their license notices.

The app uses the TECHO5 Deck agent from [HuskerMinion/techo5](https://github.com/HuskerMinion/techo5). The agent is distributed through [upstream releases](https://github.com/HuskerMinion/techo5/releases). The app downloads it on first launch and updates it independently through **Check for Agent Updates**.

If you redistribute the agent or incorporate upstream code, include the applicable upstream copyright, licence and third-party notices. See the upstream [LICENSE](https://github.com/HuskerMinion/techo5/blob/main/LICENSE) and [NOTICE](https://github.com/HuskerMinion/techo5/blob/main/NOTICE).
