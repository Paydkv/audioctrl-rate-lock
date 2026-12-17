# audioctrl-rate-lock

A fork of [McNight/audioctrl](https://github.com/McNight/audioctrl), a command-line tool for reading and writing CoreAudio device properties on macOS. This fork adds one thing: **keeping a device at a fixed sample rate**.

```sh
audioctrl-rate-lock lock --uid AA-BB-CC-DD-EE-FF:output sample-rate 44100
```

After that, when something changes the device's sample rate, it is set back automatically, usually in under a second. There is nothing else to run: the lock is remembered per device and is picked up again when the device reconnects and when you log in.

The command is `audioctrl-rate-lock`. It has all of the original's commands too, and its own name, so it can be installed next to the original `audioctrl` without either getting in the other's way.

## Why

The sample rate of an output device can change underneath you, for example when a particular application starts or comes to the front. With some Bluetooth headphones the result is broken audio for the whole system: slowed down, pitched down, lagging, and it stays that way after that application quits. Setting the rate back by hand fixes it, until the next time.

This is what the automatic fix looks like each time it happens:

```
12:00:00.000  Rate changed: 44100 Hz → 48000 Hz (device lists: 16000, 48000).
12:00:00.265  Requested 44100 Hz.
12:00:00.389  Rate changed: 48000 Hz → 44100 Hz (device lists: 16000, 44100).
12:00:00.389  Restored 44100 Hz 389 ms after the change.
```

## What differs from the original

- New commands: `lock`, `unlock`, `locks`, and the background helper behind them.
- `lock` and `unlock` accept `--uid`, including for a device that is not connected.
- `list`, `get`, `set`, `props` and raw selectors behave as in the original.

## Status

- Tested on macOS 15 (Sequoia) on Apple Silicon. Other macOS versions are untested.
- There is no Homebrew formula for this fork yet. `brew install audioctrl` from `McNight/tap` installs the original, which has no `lock`.

## Requirements

- To build: Xcode 16 or later, or its Command Line Tools. Xcode 16 itself needs macOS 14.5 or later.
- The built program declares macOS 12 (Monterey) as its minimum; see Status for what has been tested.

## Installation

```sh
git clone https://github.com/Paydkv/audioctrl-rate-lock.git
cd audioctrl-rate-lock
swift build -c release
sudo mkdir -p /usr/local/bin
sudo install .build/release/audioctrl-rate-lock /usr/local/bin/audioctrl-rate-lock
audioctrl-rate-lock --version
```

Install before locking: the background helper runs the binary that last saved or removed a lock.

## Commands

### `list` — List all audio devices

```
audioctrl-rate-lock list [--verbose] [--sort <key>]
```

Prints a table of all CoreAudio devices with their object ID, name, sample rate, input/output channel counts, and transport type.

```
    ID  Name                                 Rate   In  Out  Transport
----------------------------------------------------------------------
    71  Built-in Microphone                 48000    2    0  Built-in
    72  Built-in Speakers                   48000    0    2  Built-in
   136  AirPods Pro                         24000    1    0  Bluetooth
   130  AirPods Pro                         48000    0    2  Bluetooth
    91  Studio Display                      48000    0    2  USB
    89  BlackHole 2ch                       44100    2    2  Virtual
    55  Sample Aggregate Device             48000    2    0  Aggregate
```

| Flag | Description |
|------|-------------|
| `-v`, `--verbose` | Also print each device's UID |
| `-s`, `--sort` | Sort by `transport` (default), `id`, `name`, or `rate` |

The default sort groups devices by how they are connected, then by name: **Built-in** → **Bluetooth** → **USB** → **HDMI/DisplayPort/Thunderbolt** → **Virtual** → **Aggregate**.

A Bluetooth headset usually appears twice, as separate input and output devices with their own UIDs.

---

### `get` — Read a property

```
audioctrl-rate-lock get <device> <property>
audioctrl-rate-lock get <device>
```

Prints the current value of a property on the specified device. Omit `<property>` to dump all readable properties for that device.

**Device selection** — three options:

| Form | Behavior |
|------|----------|
| Positional `<device>` | Matches by exact UID, numeric object ID, or name substring |
| `--id <n>` / `-i <n>` | Exact numeric object ID lookup |
| `--name <pattern>` / `-n <pattern>` | Case-insensitive name substring or exact UID |

A name that matches several devices is an error that lists them; use the UID or ID instead.

```sh
audioctrl-rate-lock get Speakers volume
audioctrl-rate-lock get --id 72 sample-rate
audioctrl-rate-lock get Speakers   # dump all properties
```

Example dump output:

```
  name          Built-in Speakers
  uid           BuiltInSpeakerDevice
  model-uid     Speaker
  sample-rate   44100
  buffer-size   512
  transport     Built-in
  is-running    0
  is-hidden     0
  volume        1                     [output]
  volume-db     0                     [output]
  volume-input  1                     [input]
  mute          0                     [output]
  mute-input    0                     [input]
  pitch         0.5                   [output]
  'dsrc'        —                     [output]
  'evis'        —                     [output]
```

Control-backed properties (volume, mute, etc.) show a direction in brackets; device-level properties have none. Controls that no built-in property reads are listed at the bottom with `—` as their value.

Quirks inherited from the original:

- The bracket is the direction the property name asks for, not the control's own. An input-only device still prints `volume ... [output]`.
- `volume`, `mute` and their `-input` forms look for a control in their direction and otherwise take the first one, so they can all report the same control, as above. A second volume control can show up among the `—` rows.
- `pitch` is whatever the device's stereo-pan control is: playback speed on BlackHole, left/right balance on ordinary outputs.
- `latency` and `safety-offset` are read at global scope, where a device may not provide them. Read them through a raw selector instead: `audioctrl-rate-lock get <device> ltnc --type uint32 --scope output`.

---

### `set` — Write a property

```
audioctrl-rate-lock set <device> <property> <value>
```

Sets a writable property on the specified device. Device selection works the same as `get`.

```sh
audioctrl-rate-lock set Speakers volume 0.8
audioctrl-rate-lock set --id 72 sample-rate 48000
audioctrl-rate-lock set Speakers mute 1
```

`set` reports success as soon as the request is accepted. A sample rate change takes effect a moment later; confirm it with `get`.

---

### `lock` — Keep a device at a fixed sample rate

```
audioctrl-rate-lock lock <device> sample-rate <rate> [--foreground [--observe]]
audioctrl-rate-lock unlock <device>
audioctrl-rate-lock locks [--log <period>]
```

```sh
audioctrl-rate-lock list --verbose                                          # find the device UID
audioctrl-rate-lock lock --uid AA-BB-CC-DD-EE-FF:output sample-rate 44100   # that's it
```

| Command | Description |
|---------|-------------|
| `lock <device> sample-rate <rate>` | Lock a device, or change the rate of an existing lock |
| `unlock <device>` | Remove a lock; the device may be disconnected |
| `locks` | List locks, each device's current rate, and whether the background helper is running |

`lock` selects the device as `get` and `set` do, plus `--uid <uid>` / `-u <uid>`, which also accepts a device that is not connected right now. `unlock` looks through the saved locks first, by UID or name, so it works for a disconnected device too. Only `sample-rate` can be locked. Neither the rate nor a `--uid` is checked against a device: a mistyped UID is saved as a lock that never applies.

**What `lock` installs.** The first lock installs and starts a small background helper: a per-user LaunchAgent, with no root and no system extension. It is set to start at login and sits idle until CoreAudio reports a change. macOS may show a notification about a new background item. Removing the last lock removes the helper and the saved locks.

Two files are involved: the saved locks in `~/Library/Application Support/audioctrl-rate-lock/config.json`, and the helper's job in `~/Library/LaunchAgents/io.github.paydkv.audioctrl-rate-lock.plist`. Locks are saved by device UID. Object IDs are not used, because they change between connections and are reused by other devices.

If you move or rebuild the binary, save a lock again (`lock` without `--foreground`) so that the helper restarts from the current one.

**Seeing what happens.** `locks` tells you that the helper is running, not what each lock is doing at this moment; a lock that is paused or standing down during a call shows up only in the history. `audioctrl-rate-lock locks --log 2h` prints what the locks did in the last two hours, from the system log. It can take a few seconds, and like the `log` tool it uses, it may need an administrator account. Each line looks like this:

```
2026-01-01 12:00:00.389 Df audioctrl-rate-lock[1234:1a2b3c] [io.github.paydkv.audioctrl-rate-lock:lock] [Headphones] Restored 44100 Hz 389 ms after the change.
```

To watch live without saving a lock, hold one in the terminal until Ctrl-C. Its lines also go to the system log, so they appear in `locks --log`. If the same device has a saved lock too, both will react to a change.

```sh
audioctrl-rate-lock lock --uid AA-BB-CC-DD-EE-FF:output sample-rate 44100 --foreground
audioctrl-rate-lock lock --uid AA-BB-CC-DD-EE-FF:output sample-rate 44100 --foreground --observe   # log only
```

**What to expect.**

- **It reacts; it does not prevent.** CoreAudio has no public way to forbid other processes from changing a shared device's rate short of taking exclusive access, which would silence every other application. So the rate does change, and is set back: in testing about 0.4 s later, occasionally closer to a second. You hear a brief dropout each time.
- **Calls are left alone.** A Bluetooth device that drops below 44.1 kHz is in headset mode, typically because its microphone is in use. A lock at 44.1 kHz or above does not correct it until it returns to a music rate.
- **No endless tug-of-war.** If something sets the rate straight back more than 6 times in 10 seconds, corrections pause for a minute, then twice as long each time it happens again, up to 15 minutes.
- **The device's list of supported rates is not consulted.** A Bluetooth device's list can leave out a rate it still accepts. In the example at the top, 44100 is missing from the list while the device is at 48000, yet setting it works.
- **A rate the device refuses is not retried forever.** After 6 failed attempts the lock waits for the next change.

---

### `props` — List known properties

```
audioctrl-rate-lock props
```

Prints all built-in property names with their types and read/write status.

```
  Name           Type     R/W  Description
  --------------------------------------------
  name           string   r    Device name
  uid            string   r    Unique identifier (UID)
  model-uid      string   r    Model UID
  sample-rate    float64  r/w  Sample rate (Hz)
  buffer-size    uint32   r/w  I/O buffer size (frames)
  latency        uint32   r    Device latency (frames)
  safety-offset  uint32   r    Safety offset (frames)
  transport      uint32   r    Transport type (UInt32)
  is-running     uint32   r    I/O is active (0/1)
  is-hidden      uint32   r    Hidden device flag (0/1)
  volume         float32  r/w  Output volume scalar (0–1)
  volume-db      float32  r/w  Output volume (dB)
  volume-input   float32  r/w  Input volume scalar (0–1)
  mute           uint32   r/w  Output mute (0/1)
  mute-input     uint32   r/w  Input mute (0/1)
  clock-source   uint32   r/w  Clock source (0=fixed, 1=adjustable)
  pitch          float32  r/w  Pitch/speed (0.5=normal, BlackHole)
```

---

## Raw selectors

Any `get` or `set` command accepts a raw CoreAudio property selector when the property is not in the built-in list. Pass `--type` to specify the value type.

```sh
   # Read kAudioDevicePropertyNominalSampleRate by 4-char code
audioctrl-rate-lock get --id 72 nsrt --type float64

   # Same property by hex selector
audioctrl-rate-lock get --id 72 0x6E737274 --type float64

   # Override the property scope
audioctrl-rate-lock get --id 72 nsrt --type float64 --scope output
```

| Option | Description |
|--------|-------------|
| `-t`, `--type` | `float32`, `float64`, `uint32`, or `string` |
| `-s`, `--scope` | `global` (default), `input`, or `output` |
| `-e`, `--element` | Property element (default: `0`) |

## Uninstalling

```sh
audioctrl-rate-lock locks             # see what is locked
audioctrl-rate-lock unlock <device>   # for each lock; the last one removes the helper and the saved locks
sudo rm /usr/local/bin/audioctrl-rate-lock
```

If the binary is already gone, or the saved locks cannot be read, remove the pieces by hand:

```sh
launchctl bootout gui/$(id -u)/io.github.paydkv.audioctrl-rate-lock
rm ~/Library/LaunchAgents/io.github.paydkv.audioctrl-rate-lock.plist
rm -r ~/Library/Application\ Support/audioctrl-rate-lock
```

## Development

```sh
swift build
swift test
AUDIOCTRL_TEST_LAUNCHD=1 swift test   # also registers, replaces and removes a throwaway launchd job
```

The tests do not change any real audio device. One creates a private aggregate device, visible only to the test process, to stand in for a device that disconnects and reconnects.

`audioctrl-rate-lock agent` is the command the background helper runs. It is hidden from `--help`; it reads the saved locks once at start and holds them until stopped.

Set `AUDIOCTRL_CONFIG` to a file path to keep the saved locks in another file while trying things out. The helper is then not installed; run `audioctrl-rate-lock agent` by hand, with the same variable set.

## License

MIT; see [LICENSE](LICENSE). The original project declares MIT in its README.

Original tool by [McNight](https://github.com/McNight/audioctrl).
