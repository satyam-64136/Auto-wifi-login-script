# BOSE Wi-Fi Auto Login

A small Windows tool that signs you in to the hostel Wi-Fi captive portal automatically, so you never have to open a browser and type your username and password again.

It is a single file, `BOSE-WiFi-Setup.bat`. Double-click it, enter your login once, and it takes care of the rest.

## What it does

- Logs you in automatically when Windows starts, when you connect to the hostel network, and again whenever the connection drops and the portal asks for a login.
- Runs silently in the background. There is no window and nothing to click.
- Adds a **BOSE WiFi Login** shortcut to your desktop. Double-click it any time to log in right away and see a small result popup.
- Stores your password encrypted, readable only by your own Windows account on your own laptop.
- Needs no administrator rights and installs nothing except its own small folder.

## Requirements

- Windows 10 (version 1809 or newer) or Windows 11.
- Windows PowerShell 5.1, which is already part of Windows.
- A hostel network whose login page is a Sophos / Cyberoam style captive portal at `https://172.16.30.200:8090`. See "Customizing" if yours is different.

## Install

1. Copy `BOSE-WiFi-Setup.bat` to your laptop. Sharing it by USB, Bluetooth or the hostel LAN is best, because files received that way do not get a "downloaded from the internet" warning.
2. Double-click it. A setup window opens in a couple of seconds.
3. Enter your Wi-Fi username and password. Leave "Add a shortcut to my desktop" ticked if you want the manual login shortcut.
4. Press **Install and connect**. When you see the green tick, you are done.

If Windows shows an "Open File - Security Warning" box, right-click the file, choose **Properties**, tick **Unblock**, press OK, and run it again.

### Changing your password or repairing the install

Run `BOSE-WiFi-Setup.bat` again. It detects the existing install and the button changes to **Update my login**. The same window also has an **Uninstall from this laptop** button.

## How it works

Three things can start a login, and they are independent so that one failing does not stop the others:

| Trigger | How | Behaviour |
|---|---|---|
| Windows sign-in | A shortcut named **BOSE WiFi Auto Login** in your Startup folder, plus a scheduled task that fires 20 seconds after sign-in | Waits up to about 75 seconds for the hostel network to come up, then logs in. Only one of the two runs at a time. |
| Wake from sleep, Wi-Fi or network connects | The same scheduled task, triggered by Windows' "resumed from sleep", "Wi-Fi connected" and "network connected" events | Logs in if you are offline and the login page is reachable. Waits up to about 30 seconds for the Wi-Fi to finish reconnecting. |
| Every 2 minutes | The same scheduled task | Catches the portal logging you out later. Does nothing when you are already online. |

A laptop that wakes from sleep does not sign in to Windows again, so the Startup entry does not run then. The scheduled task covers that case.

Each run first checks whether the internet already works. If it does, it stops immediately. If it does not, it checks that the hostel login page is reachable (this works for Wi-Fi and for a cable), sends your login, and confirms that the internet works afterwards.

If the portal answers but refuses the login (for example, a wrong password), background runs pause for 30 minutes so a wrong password is never retried over and over, which could lock your account. A sign-in run or the desktop shortcut always makes a fresh attempt.

The installer also tries to tell Windows to join the **BOSE** network automatically (`netsh wlan set profileparameter`). If your BOSE profile does not exist yet or Windows refuses, the setup screen shows a tip: connect to BOSE once and tick **Connect automatically**.

## What gets installed

| Item | Location |
|---|---|
| Program files | `%LOCALAPPDATA%\BOSE-WiFi-Login\` |
| Login script | `login.ps1` |
| Encrypted credentials | `creds.xml` |
| Start-up launcher | `BOSE WiFi Auto Login.cmd` |
| Run history | `run.log` (kept small automatically) |
| Most recent background run | `last-run.txt` (one line, overwritten each time) |
| Rejection pause marker | `paused.txt` (only exists after a rejected login) |
| Uninstaller | `Uninstall.bat` |
| Start-up shortcut | `shell:startup`, named `BOSE WiFi Auto Login.lnk` |
| Scheduled tasks | `BOSE WiFi Auto Login` and `BOSE WiFi Auto Login (sign-in)` |
| Desktop shortcut | `BOSE WiFi Login.lnk` (optional) |
| Setup log | `%TEMP%\BOSE-WiFi-Setup.log` |

## Privacy and security

- Your password is saved with Windows DPAPI (`Export-Clixml`). It is not stored as readable text, and only your Windows account on your laptop can decrypt it. Copying the folder to another computer will not work.
- Your login is sent only to the hostel portal. The only other network requests are two connectivity checks (`www.msftconnecttest.com` and `connectivitycheck.gstatic.com`).
- The portal uses a self-signed HTTPS certificate. The script therefore skips certificate validation, but only inside its own process and only for the moment it sends the login. On an untrusted network, someone could in principle pretend to be the portal. Use it only on the hostel network.
- The installer is a readable script. You can open `BOSE-WiFi-Setup.bat` in Notepad and read everything it does.
- Nothing in this project contains a real username or password. Each person enters their own.

## Troubleshooting

The easiest way to find out what is going on: run `BOSE-WiFi-Setup.bat` and press **Check my setup**. It builds a report (start-up entry, the scheduled tasks and when they last ran, the Wi-Fi profile, whether the login page is reachable right now, and the recent log lines), copies it to the clipboard and opens it in Notepad. Paste it when you ask for help.

To look yourself, open PowerShell and run these.

What the login script did at the last start-ups:

```powershell
Get-Content "$env:LOCALAPPDATA\BOSE-WiFi-Login\run.log" -Tail 20
```

What the setup window did:

```powershell
Get-Content "$env:TEMP\BOSE-WiFi-Setup.log" -Tail 20
```

Whether the tasks exist:

```powershell
Get-ScheduledTask -TaskName 'BOSE WiFi Auto Login*' | Select-Object TaskName, State
```

Whether Windows lists the start-up entry:

```powershell
Get-CimInstance Win32_StartupCommand | Where-Object { $_.Name -like '*BOSE*' -or $_.Command -like '*BOSE*' } | Format-List Name, Command, Location
```

`last-run.txt` holds a single line with the time and result of the most recent background run. If its time is old, the scheduled task is not running.

How to read `run.log`:

| Line | Meaning |
|---|---|
| `sign-in launcher started by Windows` | Windows ran the start-up entry. If this is missing after a restart, the Startup app is switched off (Settings, Apps, Startup) or was removed. |
| `sign-in run started` | The login script began. |
| `login page reachable after N check(s)` | The hostel network was found. A large N means the Wi-Fi was slow to connect. |
| `login page never became reachable` | Windows did not join the hostel network within about 75 seconds. Check that **Connect automatically** is ticked for BOSE. |
| `login attempt 1: ... status=[LIVE]` | The portal accepted the login. |
| `the portal refused the login` | Wrong password, or the portal's own login limit was reached. The portal's message is in the line. |
| `skipped: paused after an earlier rejected login` | A background run is waiting out the 30 minute pause. Use the desktop shortcut, or run setup and press **Update my login**. |

Common fixes:

- **Not logging in after a restart:** make sure the **BOSE WiFi Auto Login** switch is on in Task Manager, Startup apps, and that Windows joins BOSE by itself.
- **Wrong password saved:** run setup again and press **Update my login**.
- **Security software removed a file:** allow the folder `%LOCALAPPDATA%\BOSE-WiFi-Login`, then run setup again.
- **The portal has a limit on simultaneous logins:** log out the other device first.

## Uninstall

Run `BOSE-WiFi-Setup.bat` and press **Uninstall from this laptop**. This removes the program folder, both scheduled tasks, the Startup shortcut and the desktop shortcut. You can also run `Uninstall.bat` from the program folder.

## Customizing

The portal address and the Wi-Fi name are plain values near the top of the embedded login script inside `BOSE-WiFi-Setup.bat`:

- `$global:PortalHost` and `$global:PortalPort` set the portal address (default `172.16.30.200` and `8090`).
- `name=BOSE` in the `netsh wlan set profileparameter` line sets the Wi-Fi name used for the auto-connect attempt.

The login request is the standard one used by Sophos / Cyberoam portals (`/login.xml` with `mode=191`). A different kind of portal needs a different request.

## Limitations

- Windows only.
- Written for the portal type described above. If the hostel changes its portal, the login request may need updating.
- If Windows never joins the hostel Wi-Fi, no script can log you in. Make sure the network is set to connect automatically.
- Antivirus programs can be cautious about scripts that run hidden. The tool does nothing hidden beyond starting its own login script without a window.

## Testing

The login logic (internet checks, waiting for the network, rejected logins and the pause, one sign-in run at a time, special characters in passwords) was tested against a simulated portal. The installer's background work (files, scheduled tasks, shortcuts, uninstall) was tested with the Windows-specific calls replaced by stand-ins. The setup window and the Windows integration itself need to be confirmed on a real laptop, and `run.log` is there to make that easy.
