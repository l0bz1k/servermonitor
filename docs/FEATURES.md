[Русский](FEATURES.ru.md)

# Features and how they work

Based on a study of how Server Monitor 1.8 (5) talks to a LOM, made to work with the same servers. The project contains no code or files from Apple.
Checked with Xserve3,1 (LOM 1.19, product ID 4) in December 2026: sensors on five servers, `hwmond` data on one with Mac OS X Server 10.6.8.

**Checked**: compared with a real LOM. **Not checked**: the same command or format as the original, but never tried on real hardware.

## Monitoring

| Feature | Command | Status |
|---|---|---|
| Sensors and their limits | `sdr dump` | checked |
| Readings | `raw 0x04 0x2d <number>` | checked, same values as `ipmitool sensor` |
| Power supplies | same, sensors `PS1/PS2 Status`, bits 0, 1, 3, 6 | presence checked; failure and missing input only in tests |
| Power, enclosure, lock, identifier light | `raw 0x00 0x01` | power and light checked; enclosure and lock not checked |
| LOM version | `raw 0x06 0x01` | checked |
| Name, model, serial number, OS, processor, memory, up time | `raw 0x36 0x02 0x00 <parameter> <set> <block>` | checked |
| Memory modules, ECC errors | parameters `0xC2`, `0xC9` | checked; the server had no errors, other counts only in tests |
| Drives, SMART, RAID | `0xC3`, `0xC5` | checked; states of failure not checked |
| Network interfaces | `0xC4`, `0xC6` | checked |
| UPS and batteries | `0xCA` | not checked |
| Event log | `-c sel elist` | checked |

One poll is one `ipmitool -v exec` session: about 1.5 s, or 7.5 s with `hwmond` data.

### Why Memory, Drives, Network and parts of Info can be empty

The LOM does not measure these. `hwmond`, a service of Mac OS X Server, writes them into the LOM. Without it the LOM returns empty fields, and the app shows “--” and “None”. It never invents a reading.

## Control

| Feature | Command | Status |
|---|---|---|
| Identifier light | `raw 0x00 0x04 0x01 0x01`, `raw 0x00 0x04 0x00` | checked |
| Shut Down… (by the operating system) | `raw 0x36 0x04 0x01` | checked. The LOM does not report whether the system closed down cleanly |
| Restart… (by the operating system) | `raw 0x36 0x04 0x02` | not checked |
| Shut Down Now… | `raw 0x00 0x02 0x00` | checked |
| Restart Now… | `raw 0x00 0x02 0x03` | not checked |
| Power On… | `raw 0x00 0x02 0x01` | checked |
| Eight startup options | `raw 0x00 0x08 …`, parameters 4, 5, 7 | normal start: accepted by the LOM; others not checked |
| Set LOM Clock… | `raw 0x0a 0x49 <UTC time>` | checked |
| Clear Event Log… | `sel clear`, then `raw 0x0a 0x40` | checked |
| Edit Accounts | read `0x06 0x44/0x46`, write `0x06 0x45/0x47/0x43` | adding and deleting checked |
| Configure LOM… | read `0x0c 0x02`; write `0x0c 0x01` (4, 6, 12, 3), `0x36 0x21`, `0x06 0x02` | reading checked, writing only in a simulation |
| Server name in the LOM | `raw 0x36 0x01 0x02 …`; name in mail `0x30 0xb3` (parameter 1) | only in a simulation. `hwmond` may write its own name over it |
| Reset ECC Error Count | `raw 0x36 0x01 0xc9 <set> …` | not checked |
| System Profiler report | `-l 2 raw 0x36 0x03`, then parameter `0xC8` | not checked; needs `hwmond` |

After power on or off the LOM leaves the network for 20–40 s. The app shows the operation in that time, not a connection error.

Configure LOM… and Edit Accounts send only what you changed, the address last, then log in again and compare. A new address that answers to ping is refused. The account the app itself uses cannot be deleted or lowered.

To set the clock by hand: `TZ=UTC ipmitool … sel time set now`. Without `TZ=UTC`, ipmitool 1.8.19 is off by your time zone.

### Configure Local Machine

Done on the Xserve itself by “Configure Lights-Out Management” (`LOMSetup/`; Intel from OS X 10.9, Apple silicon from macOS 11). It is inside the app and can be copied on its own. It sends its requests to Apple's `AppleKCS` driver and also works from a command line: `lomsetup show`, `set`, `port`, `restore-defaults`.

    T="Configure Lights-Out Management.app/Contents/MacOS/lomsetup"
    "$T" show                                   # changes nothing
    sudo "$T" set --ip 192.168.1.50 --mask 255.255.255.0 --router 192.168.1.1 --user lomadmin
    sudo "$T" port 1                            # Ethernet port, Early 2009 only

**Not checked through the driver**, only the same requests over the network. The driver is missing in macOS 10.13.6 and 12.7.6; the exact version that dropped it is unknown.

## Notifications

The LOM sends the mail. The app only reads and writes the settings, so neither the app nor `hwmond` has to run.

| What | Command | Status |
|---|---|---|
| Read | `0x30 0xB2` (2, 3, 4, 5, 7), `0x04 0x10/0x13`, `0x0c 0x02` (0x12) | checked |
| From, To, Subject, SMTP server | `0x30 0xB3` | checked: a message arrived |
| Who hears about what | filters `0x04 0x12` (6, 7), policies (9), recipients `0x0c 0x01` (0x12, 0x13, 0xC4) | checked |
| Send Test Email | `0x04 0x16` | checked. `0x81` means that the LOM is still busy with the last message; the app waits, clears it, and at last offers to restart the LOM |
| Notifications on the Mac | `UNUserNotificationCenter` | not checked |

- The LOM has no user name or password for a mail server. If the server offers `AUTH`, the LOM tries it with an empty name and gives up. The server must accept mail from the LOM and not offer it `AUTH`; in postfix that is `smtpd_sasl_exceptions_networks`.
- **The mail server must not run on the same Xserve.** LOM and server share an Ethernet port and cannot see each other. In a test such a LOM stopped answering IPMI, though it still answered ping, and a restart of the LOM did not help within 7 minutes. The app warns you before it writes such a setting.
- Your Mac looks up the mail server's address and the LOM stores the number. If the address changes, save the settings again.
- At most 4 recipients and 64 Latin characters per line.
- “Use these settings for all servers in group …” writes recipients, server and devices to the LOMs of the same group. From and Subject stay as they are.

Notifications on the Mac appear when a sensor, drive, memory module, interface or the enclosure changes its state, when a server is switched on or off by someone else, and when a LOM fails to answer twice in a row or comes back. At most one per server in 5 minutes.

## Finding servers

| How | Request | Status |
|---|---|---|
| Your own network segment | Bonjour, `_xservelom._udp` | not checked |
| Any subnet | `Get Channel Authentication Capabilities` to UDP 623 of every address, twice | checked: a /24 in 5 s |

Formats: `192.168.10.0/24`, `192.168.10.0/255.255.255.0`, `192.168.10.30-60`, several with commas, at most 65536 addresses. Any device with IPMI answers, not only an Xserve. Nothing is changed.

## Lists

Import and Merge read text lines (address, user name, interval) and files saved by Apple's Server Monitor. Those contain no passwords; the app asks once for a shared one. Mail settings from the file are filled in but stay switched off.

## Differences from the original

- Its own icons and texts. `scripts/build.sh --original` takes them from your own copy of Apple's program, for your use only.
- It can update itself from GitHub (`GET /repos/l0bz1k/servermonitor/releases/latest`). It waits while a dialog is open or a server is being switched.
- The app sends no mail by itself; the LOM does.
- Server names come from DNS if the LOM has none.
- A server that does not answer a short question is skipped at once, so that it does not hold up the others.
- After a wrong password automatic polling stops until Update Now or a change of the server.
- Fault flags for blowers and drives are written to the log. The blower flag can appear at power on with all blowers in order.
- The first column sorts by state: running, switched off, not reachable; within a group if you use groups.
- All LOM passwords are in one keychain item.
- No Xserve G4 and G5: they have no IPMI.

## Rules for states

- Limits: non-recoverable (`0x24`) is a failure, all others (`0x1B`) a warning. All limits of an Xserve3,1 are non-critical, so its sensors only ever turn yellow.
- Power supply: failed is a failure; no input or the wrong type is a warning.
- A sensor without a reading is not shown and never counts as healthy.
- A group has the worst state of its sensors.
