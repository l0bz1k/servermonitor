# Server Monitor 2027

[Русский](README.ru.md)

A Mac app for watching and controlling Apple Xserve servers through their Lights-Out Management (LOM). It does what Apple's Server Monitor did, runs on macOS 11 and later (Apple silicon and Intel), and adds a few things the original never had.

![A tour of the app with mock data: server list, sensors, a stopped blower, mail settings, event log, search for LOMs](docs/demo.gif)

*Recorded with built-in mock data.*

## What it does

- **Monitoring**: temperatures, blowers, voltages and power supplies with limits and graphs. Memory, drives, RAID, network and UPS as well, if the server runs Mac OS X Server with `hwmond`.
- **Control**: power on, restart, shut down, startup options, the identifier light.
- **Event log** of the LOM: read, save, clear, set the LOM clock.
- **Email** sent by the LOM itself, and notifications on your Mac while the app is running.
- **Finding LOMs** in any subnet.
- **LOM settings** over the network: name, address, Ethernet port, accounts.
- **Lists**: groups, import of lists saved by Apple's Server Monitor.

Every feature with its IPMI command, and whether it was checked on real hardware: [docs/FEATURES.md](docs/FEATURES.md).

## Requirements

- macOS 11 or later.
- `ipmitool`: `brew install ipmitool` (tested with 1.8.19).
- An Intel Xserve. Tested with the Early 2009 model (Xserve3,1). The G4 and G5 models have no IPMI and are not supported.

## Installation

Download the app from [Releases](https://github.com/l0bz1k/servermonitor/releases) and move it to Applications.
It is not notarized by Apple, so macOS refuses to open it the first time. Allow it in System Settings > Privacy & Security.

To build it yourself you need Xcode:

    git clone https://github.com/l0bz1k/servermonitor.git
    cd servermonitor
    ./scripts/build.sh          # the result is in build/

### Updates

**Server Monitor > Update Automatically at Launch** is off until you choose it. With it, the app looks for a new version on GitHub every time it starts, downloads it, puts it in place and opens again. **Check for Updates…** does the same when you ask, and lets you decide.
The app compares the download with the SHA-256 that GitHub publishes and checks its signature, name and version before it replaces anything. It contacts GitHub only for this and sends nothing about you or your servers.

After each new version macOS asks once for access to the saved passwords. They are all in one keychain item; click Always Allow.

## Using it

- **Add Server** needs the address of the LOM (not of the server), and the name and password of a LOM account.
- Hold **Option** to turn Shut Down… and Restart… into their immediate versions.
- **Server > Find Servers…** scans a subnet such as `192.168.10.0/24`. No password is needed.
- **Edit Notifications** stores the mail settings in the LOM. The mail server must run on another computer than that Xserve and must not offer the LOM `AUTH`. [Details](docs/FEATURES.md#notifications)
- **Server > Configure Local Machine** offers a small separate program, “Configure Lights-Out Management”, to be copied to an Xserve and run there. It needs Apple's `AppleKCS` driver, which newer versions of macOS lack.

From Terminal:

    APP="build/Server Monitor 2027.app/Contents/MacOS/Server Monitor 2027"
    swift test                                   # parsing and logic, on recorded answers of a real Xserve
    "$APP" --mock                                # the interface with mock data, no server needed
    "$APP" --scan 192.168.10.0/24                # which addresses answer as a LOM
    IPMI_PASSWORD=… "$APP" --probe ADDRESS USER  # one poll of a real LOM

## Security

IPMI 2.0 has known weaknesses: a LOM hands out a password hash to anyone who can reach it. Keep LOMs in a separate management network, never on the internet, and use long passwords.
Passwords are stored in your keychain. The optional diagnostics file contains commands and errors, never passwords.

## Source code

`Sources/LOMKit` talks to `ipmitool`, reads the answers and applies the rules. `Sources/ServerMonitor` is the interface. `LOMSetup` is the separate program for the Xserve, in C and Objective-C.

## About Apple's Server Monitor

This is an independent project. It is not made, approved or supported by Apple. Apple, Mac, macOS and Xserve are trademarks of Apple Inc.
The repository contains no files from Apple's program. If you own a copy, put it at `legacy/Server Monitor.app` and run `./scripts/build.sh --original` to get its icons and texts, for your own use only: do not pass that build on.
The original was part of Apple's Server Admin Tools; [this Apple article](https://support.apple.com/en-us/101286) says where to get them.

## License

[MIT](LICENSE)
