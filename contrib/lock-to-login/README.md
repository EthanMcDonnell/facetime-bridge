# lock-to-login

For a Mac where the answering agent runs in its own macOS user, in a background fast-user-switch session, while someone else uses the Mac.

When the front user's screen is locked, the agent can't answer: Notification Center in the agent's session switches to lock-screen mode (`lockscreenMode: locked-shield`, or `screen-off` with the display asleep) and its call windows expose no Accessibility tree, so `probe` reports `idle` for the whole ring. At the login window it reports `lockscreenMode: unlocked` and the ring card is normal, with the display on or off.

`lock-to-login` runs as a LaunchAgent in the **front user's** session. A second after that user's screen locks, it switches the Mac to the login window with `SACSwitchToLoginWindow` (private `login.framework`). The front user's session keeps running, and getting back in still takes their password, the same as unlocking.

It can also reload launchd jobs in the agent's session whenever the front user's session leaves or returns to the screen. Use this for the voice software that reads and writes BlackHole in the agent's session. In testing, an audio job in the agent's session that had been loaded from the front user's session, while that session was in front, went silent once the login window took over: it played into BlackHole and nothing arrived. Restarting its process didn't help, and neither did reloading it from a process in the agent's own session. Reloading it from the front user's session after each switch did. Why the load context matters isn't known.

## Build and install

```bash
xcrun swiftc -O contrib/lock-to-login/lock-to-login.swift -o /tmp/lock-to-login
sudo install -o root -g wheel -m 755 /tmp/lock-to-login /usr/local/libexec/lock-to-login
```

Install it root-owned so neither user's processes can replace it.

To reload jobs, the front user needs to run `launchctl` as the agent user without a password. Add a sudoers rule with `sudo visudo -f /etc/sudoers.d/lock-to-login`:

```
frontuser ALL=(agentuser) NOPASSWD: /bin/launchctl
```

Then create `~/Library/LaunchAgents/local.lock-to-login.plist` in the **front user's** account, with one `--reload` per job. Each job's plist must be at `~agentuser/Library/LaunchAgents/<label>.plist`.

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.lock-to-login</string>
<key>ProgramArguments</key><array>
  <string>/usr/local/libexec/lock-to-login</string>
  <string>--agent</string><string>agentuser</string>
  <string>--reload</string><string>com.example.voice</string>
</array>
<key>LimitLoadToSessionType</key><string>Aqua</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>/tmp/lock-to-login.log</string>
<key>StandardErrorPath</key><string>/tmp/lock-to-login.log</string>
</dict></plist>
```

```bash
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.lock-to-login.plist
```

Without `--agent` and `--reload` it only switches to the login window on lock.

## Check it

Lock the screen. The login window should appear within about a second, and the log should show:

```
2026-01-01 12:00:00 screen locked; switching to the login window: 0
2026-01-01 12:00:00 this session left the screen (owner now root)
2026-01-01 12:00:03 reloaded com.example.voice (session left the screen; screen owner root): bootout=0 bootstrap=0
```

A reloaded voice job needs time to start before a call works. A call in the first few seconds after a switch may be silent.
