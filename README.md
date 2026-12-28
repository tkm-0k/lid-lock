# Lid Lock

Lock a MacBook session when its lid closes. A small Swift process listens for lid events and asks macOS to put the displays to sleep after confirming the lock.

I use this on a Mac that keeps working after I close the lid. Sleep and power management stay under your control. Lid Lock has no menu bar item or network service.

## Before relying on it

**Experimental.** This uses the private macOS symbol `SACLockScreenImmediate` and an undocumented session flag. They can change on any OS update. A sleeping Mac may suspend the process before it receives the event. Use the system lock shortcut (Control–Command–Q) when you need to be sure. Keep macOS password requirements enabled.

An attached external display can sleep too. This is usually unsuitable for closed-display desktop setups. The tool does not change system sleep, charging or wake settings.

## Try it

Use a MacBook with a recent macOS SDK and Xcode Command Line Tools. Build from a stable folder you own.

```sh
git clone https://github.com/tkm-0k/lid-lock.git
cd lid-lock
./build.sh
./lid-lock --test
./lid-lock --status
```

Example on an unlocked laptop after installation

```text
LaunchAgent      loaded
Lid sensor       open
Lock function    available
Session lock     unconfirmed
```

`--test` checks the sensor and symbol without locking. `--status` checks registration and the current session. Neither proves that the lock will succeed. Save your work before running **`./lid-lock --test-lock`**, which actually locks your session. Unlock and check the exit status.

## Run at login

```sh
./build.sh --install
```

The installer creates a per-user LaunchAgent at `~/Library/LaunchAgents/local.lid-lock.plist`. It resolves a bookmark to the build folder. Keep the executable there. To test real events, close the lid, reopen it and verify that macOS asks for authentication. Repeat on power and battery, and after macOS updates.

Lid Lock retries once if confirmation is slow. Reopening stops pending checks. On failure it skips the display sleep request and writes to the macOS log.

```sh
log show --last 10m --predicate 'subsystem == "local.lid-lock"'
```

## Remove or develop

Run `./lid-lock --uninstall` before removing the folder. Check `--status` for “not loaded”. Run `./build.sh && ./test.sh` for the state machine and CLI tests. They neither lock the Mac nor install a service.

[MIT](license)
