import Foundation

/// The texts of the program by key. `scripts/build.sh --original` can put those of Apple's Server Monitor in their place.
enum Texts {
    static let messages: [String: String] = [
        // Words
        "UNKNOWN": "--", "UNKNOWN-STATE": "Unknown", "YES": "Yes", "NO": "No", "NORMAL": "Normal", "WARNING": "Warning", "FAILURE": "Failure", "HIGH": "High",
        "CELL-TITLE": "%@:", "NO-DEVICES": "None", "NO-SELECTION": "Nothing selected",
        "MEMORY-NAME": "Memory", "DRIVES-NAME": "Drives", "POWER-NAME": "Power", "NETWORK-NAME": "Network", "TEMP-NAME": "Temperature",
        "FANS-NAME": "Blowers", "SECURITY-NAME": "Security", "SECURITY-LOCK": "Enclosure lock", "LOCKED": "Locked", "UNLOCKED": "Unlocked",
        // Toolbar and buttons
        "ADD-ITEM-TOOL": "Add Server", "EDIT-ITEM-TOOL": "Edit Server", "DELETE-ITEM-TOOL": "Delete Server", "DELETE-ITEMS-TOOL": "Delete Servers",
        "EXPORT-ITEMS-TOOL": "Export", "IMPORT-ITEMS-TOOL": "Import", "MERGE-ITEMS-TOOL": "Merge", "SEARCH-ITEMS-TOOL": "Search",
        "SHOW-LOG": "Show Log", "HIDE-LOG": "Hide Log",
        "POWER-ON": "Power On…", "POWER-OFF": "Shut Down…", "POWER-OFF-IMMEDIATE": "Shut Down Now…", "RESTART": "Restart…", "RESTART-IMMEDIATE": "Restart Now…",
        // Connection
        "STARTING": "Monitoring of “%@” begins", "WAIT-RESPONSE": "Waiting for an answer", "CONNECT-OKAY": "The LOM answered",
        "CONNECT-FAIL": "The LOM cannot be reached", "CONNECT-AUTH": "Wrong user name or password", "CONNECTED": "Connected", "DISCONNECTED": "Connection lost",
        "NO-RESPONSE-SINCE": "No answer since %@", "INCOMPREHENSIBLE": "The answer could not be read", "IP-NOT-VALID": "%@ is not a usable address",
        "UPDATE-DISABLED": "Automatic updates are off", "FREQ-IS": "Updated every %@ seconds", "FREQ-CHANGED": "From now on updated every %@ seconds",
        // Changes
        "COND-WORSENED": "(worse than before)", "COND-IMPROVED": "(better than before)", "DRIVE-CHANGE": "The state of a drive changed",
        "POWER-CHANGE": "The state of the power supply changed", "NETWORK-CHANGE": "The state of the network changed", "TEMP-CHANGE": "The state of a temperature changed",
        "FAN-CHANGE": "The state of a blower changed", "SECURITY-CHANGE": "The state of the enclosure changed",
        // Readings
        "POWER-FORMAT": "<ICON> <VALUE> V, <STATE>", "CURRENT-FORMAT": "<ICON> <VALUE> A, <STATE>", "WATT-FORMAT": "<ICON> <VALUE> W, <STATE>",
        "FAN-FORMAT": "<ICON> <VALUE> rpm, <STATE>", "TEMP-FORMAT-C": "<ICON> <VALUE> °C, <STATE>", "TEMP-FORMAT-F": "<ICON> <VALUE> °F, <STATE>",
        "SECURITY-FORMAT": "<ICON> <STATE>", "GRAPH-FAN-RPM": "%@ rpm", "GRAPH-TEMP-C": "%@ °C", "GRAPH-TEMP-F": "%@ °F",
        "GRAPH-VOLTS-V": "%@ V", "GRAPH-VOLTS-A": "%@ A", "GRAPH-VOLTS-W": "%@ W",
        // Information, memory, drives, network
        "LOM-VERSION": "LOM firmware", "PROCESSOR": "<COUNT> × <SPEED> GHz", "RAM-KB": "%@ KB", "RAM-MB": "%@ MB", "RAM-GB": "%@ GB", "RAM-TB": "%@ TB",
        "RAM-NAME": "Name", "RAM-SIZE": "Size", "RAM-SPEED": "Speed", "RAM-TYPE": "Type", "RAM-TYPE-ECC": "ECC", "RAM-STATUS": "State", "RAM-ECC-COUNT": "ECC errors",
        "RAM-TEST-FAILED": "This module did not pass the memory test at startup.", "MEMORY-N": "Slot %d", "DRIVE-N": "Drive %d", "INTERFACE-N": "Interface %d",
        "SMART-WARNING": "Failure expected soon", "LINK-UP": "Up", "LINK-DOWN": "Down",
        "RAID-STATUS": "RAID state", "RAID-ONLINE": "Online", "RAID-OFFLINE": "Offline", "RAID-MISSING": "Missing", "RAID-DEGRADED": "Degraded", "RAID-FAILED": "Failed",
        "RAID-FORMING": "Being created", "RAID-RUNNING": "Running", "RAID-PENDING": "Stopped", "RAID-STANDBY": "Standby", "RAID-BUILDINPROGRESS": "Rebuilding, %d%% done",
        // UPS
        "UPS-SOURCE": "Source", "UPS-SOURCE-AC": "Mains", "UPS-SOURCE-DC": "Battery", "UPS-STATUS": "State", "UPS-VOLTAGE": "Voltage", "UPS-VOLTAGE-VALUE": "<VALUE> V",
        "UPS-CURRENT": "Current", "UPS-CURRENT-VALUE": "<VALUE> A", "UPS-CONNECTION": "Connection", "UPS-USB": "USB", "UPS-ETHERNET": "Ethernet", "UPS-SERIAL": "Serial",
        "UPS-IS-READY": "(full)", "UPS-IS-CHARGING": "(full in <VALUE> min)", "UPS-IS-IN-USE": "(<VALUE> min left)",
        // Power control
        "POWER-CONTROL-RESTART-MENU-DESCR": "Then start:", "POWER-CONTROL-POWER-ON-MENU-DESCR": "Start:",
        "POWER-CONTROL-SHUT-DOWN-INSTRUCTIONS": "Enter an administrator account of the LOM to shut this server down.",
        "POWER-CONTROL-RESTART-INSTRUCTIONS": "Enter an administrator account of the LOM to restart this server.",
        "POWER-CONTROL-POWER-ON-INSTRUCTIONS": "Enter an administrator account of the LOM to switch this server on.",
        "SHUTDWN-REQUESTED": "Asked the server to shut down", "SHUTDWN-SUCCESS": "The server is shutting down", "SHUTDWN-IMMEDIATE-REQUESTED": "Asked the LOM to switch the server off",
        "SHUTDWN-IMMEDIATE-SUCCESS": "Switched off", "RESTART-REQUESTED": "Asked the server to restart", "RESTART-IMMEDIATE-REQUESTED": "Asked the LOM to restart the server",
        "RESTART-SUCCESS": "The server is restarting", "POWERON-REQUESTED": "Asked the LOM to switch the server on", "POWERON-SUCCESS": "The server is starting",
        "CONFIG-REQUESTED": "Settings sent to the LOM", "CONFIG-SUCCESS": "The LOM uses the new settings", "CONFIG-FAILED": "The LOM did not take the settings",
        // Report and mail
        "PROFILE-REQUESTED": "Asked the server for a System Profiler report", "PROFILE-RECEIVED": "The System Profiler report has arrived", "PROFILE-FAILED": "No System Profiler report",
        "EMAIL-SUBJECT": "Hardware message", "EMAIL_TEST_OK_MESSAGE": "The test message was sent.", "EMAIL_TEST_FAILED_MESSAGE": "The test message was not sent.",
        // Lists, log, keychain
        "LOG-FOR-SERVER": "Log of “%@”", "LOG-NO-SAVE-TITLE": "The log was not saved.", "LOG-NO-SAVE-MSG": "The file could not be written.",
        "EXPORT-NAME": "Server List", "EXP-NO-SAVE-TITLE": "The list was not exported.", "EXP-NO-SAVE-MSG": "The file could not be written.",
        "IMP-NO-SAVE-TITLE": "The list was not imported.", "IMP-NO-SAVE-MSG": "The file could not be read.",
        "IMP-FORMAT-TITLE": "One server per line: address, user name, interval in seconds",
        "SERVER_N_WRONG_FORMAT": "Line of server %d: address, user name and interval are expected.", "SERVER_N_WRONG_IP_FORMAT": "Line of server %d: the address cannot be used.",
        "KC-NO-SAVE-TITLE": "The password was not saved.", "KC-NO-SAVE-MSG": "The keychain did not accept it. It will be asked for again.",
        "ITEM-DUP-TITLE": "This server is already in the list.", "ITEM-DUP-MSG": "Every address can be in the list only once.",
        // Accounts and addresses
        "NEW_ACCOUNT": "lomadmin", "ADMIN_ACCOUNT_TYPE": "Administrator", "USER_ACCOUNT_TYPE": "User", "DISABLED_ACCOUNT_TYPE": "Disabled",
        "INVALID_FORMATTED_IP": "This is not a usable address.", "INVALID_FORMATTED_IP_INSTRUCT": "Enter four numbers from 0 to 255 with dots between them.",
        "INVALID_USER_SERVER": "The address or the user name is missing.", "INVALID_USER_SERVER_INSTRUCT": "Both are needed to log in to the LOM.",
        "INVALID_USERNAME_LENGTH": "The user name has the wrong length.", "INVALID_USERNAME_LENGTH_INSTRUCT": "A LOM allows 1 to 16 characters.",
        "INVALID_PASSWORD_LENGTH": "The password has the wrong length.", "INVALID_PASSWORD_LENGTH_INSTRUCT": "A LOM allows 8 to 20 characters.",
        "PASSWORDS_DONT_MATCH": "The two passwords differ.", "PASSWORDS_DONT_MATCH_INSTRUCT": "Enter the same password in both fields.",
    ]

    /// Names and states as the LOM and hwmond spell them.
    private static let names: [String: String] = [
        "UNKNOWN": "--", "POWER-SUPPLY-FAILED": "The power supply is defective", "POWER-SUPPLY-INPUT-MISSING": "The power supply gets no power",
        "POWER-SUPPLY-CONFIGURATION-ERROR": "The power supply does not fit this server",
        "CPU A HS": "CPU A Heat Sink", "CPU B HS": "CPU B Heat Sink", "IOH HS": "I/O Hub Heat Sink", "IOH Power": "I/O Hub Power",
        "full-duplex": "Full", "half-duplex": "Half", "ata": "ATA", "atapi": "ATAPI", "internal": "Internal", "media-bay": "Internal", "N/A": "--",
        "RackMac1,1": "Xserve G4", "RackMac1,2": "Xserve G4", "RackMac3,1": "Xserve G5", "Xserve1,1": "Xserve (Late 2006)", "Xserve2,1": "Xserve (Early 2008)", "Xserve3,1": "Xserve (Early 2009)",
        "L Chunnel In": "Left Air Inlet", "R Chunnel In": "Right Air Inlet", "Est Input Power": "Input Power (estimated)",
    ]
    static func name(_ k: String) -> String {
        if let n = names[k] { return n }
        var t = k
        for (a, b) in [("PSU", "PS"), ("STBY", "Standby"), (" Pwr", " Power")] { t = t.replacingOccurrences(of: a, with: b) }
        return t
    }

    /// Entity IDs of the IPMI 2.0 specification, table 43-13, as far as an Xserve uses them.
    static let entities: [Int: String] = [
        3: "Processor", 4: "Disk", 7: "System Board", 8: "Memory Module", 9: "Processor Module", 10: "Power Supply", 11: "Add-in Card", 12: "Front Panel", 13: "Back Panel",
        15: "Drive Backplane", 16: "Expansion Board", 19: "Power Unit", 20: "Power Module", 21: "Power Management", 23: "System Chassis", 26: "Disk Drive Bay", 29: "Fan",
        30: "Cooling Unit", 32: "Memory Device", 39: "External Environment", 40: "Battery", 44: "I/O Module",
    ]
}
