# TP-7 freezes under a steady stream of volume CCs

**Status: open, not fixed.** Found 2026-12-04 while testing the Logic plug-in; out of scope for the plug-in work,
because the shipping app does it too. Backlog entry: `notes/FEATURES.md` ("tp-7 freezes…").

## Symptom

A TP-7 receiving an LFO on a track's volume (CC 7) works normally for a few seconds to two minutes, then
**freezes**: the screen stops updating, audio stops, the buttons do nothing. Only a hard power cycle recovers it.

Two side effects that look like bugs elsewhere but are not:

- **A frozen TP-7 still looks connected.** Its MIDI port stays listed and online in CoreMIDI, so no app or plug-in
  can tell it has hung (messages are accepted and go nowhere).
- **After the power cycle, its MIDI port is gone until the cable is replugged.** The TP-7 comes back as an audio
  device, but CoreMIDI lists no TP-7 destination at all; replugging the USB-C cable brings the port back (the same
  endpoint, same unique ID). So "no tp-7 port found" in the plug-ins after a freeze is correct: there is no port.
  Measured by polling `MIDIGetDestination` every 0.5 s across a power cycle (absent from the power cycle until the
  replug).

## Reproduced

All with the same LFO (track 1, volume, sine, 1 beat, centre 69, depth 30: about 30-60 distinct CC 7 values per
second of the cycle), TP-7 in **`sync`** MIDI mode, connected by USB-C.

| sender | how it sends | about | tape | froze after |
|---|---|---|---|---|
| iPhone, **App Store app 1.1.1**, 99 bpm | one message per send, timestamp 0 | 40/s | rolling | ~18 s |
| iPhone, App Store app 1.1.1, 99 bpm | same | 40/s | **stopped** | ~90-120 s |
| Mac app (1.2.0 dev build), 65 bpm | same | 26/s | rolling | ~5 s |
| Logic plug-in (direct send), 65 bpm | batched per buffer, timestamped ≤12 ms ahead | 35/s | rolling | a few s (3 times) |
| the plug-in in a test host, no Logic | same | 35/s | rolling | ~22 s |
| replay of the plug-in's bytes, no plug-in | one per send, timestamp 0 (the app's way) | 35/s | rolling | ~62 s |
| replay, **capped** | same | **10/s** | rolling | **not in 5 min** (once) |

What this rules out:

- **Not the plug-ins, not the refactors.** The shipping 1.1.1 app on an iPhone does it, with no Mac involved. The
  app's send path (`USBMidi`, `AutomationEngine`, `ClockEngine`) is unchanged since 1.1.1 apart from Mac-only guards.
- **Not timestamps or batching.** Plain one-message-per-send at timestamp 0 does it.
- **Not Logic.** Logic sends a reset burst to every MIDI port on play (CC 1, 2, 4, 64 = 0, channel pressure 0 and
  pitch bend centre on all 16 channels: 96 messages in ~3 ms) and Mackie Control SysEx probes
  (`F0 00 00 66 …`) whenever a port appears. With the plug-in sending elsewhere, the TP-7 took those three times
  without freezing; and it freezes with Logic closed.
- **Not the TP-7's own clock output.** It froze with the tape stopped (in `sync` mode it sends clock only while
  moving), though later than with the tape rolling.
- **Not the message content.** Ordinary 3-byte `B0 07 vv` on channel 1, values in range.

What it points at: the **rate**. 26-40 messages a second froze it every time, after a time that varies a lot (5 s
to 2 min); 10 a second survived 5 minutes, but sounds stepped. The TP-7 redraws the track volume on screen for
every message, which is one suspect for where the firmware falls over.

This is very likely the "unresponsive state that only a reboot clears" already noted in `RESEARCH.md` (the CC 120
/ CC 7 tests, 2026-09): rare there because the probes sent few messages.

## Reproducing it

`tools/midi/ccflood` sends exactly this kind of stream (no app, no host):

```bash
cd tools/midi && ./build.sh
./ccflood TP-7 35 120      # port name, messages a second, seconds
```

It sends a 1-beat sine on CC 7, channel 1, centre 69 ± 30 (in the app's 0-99 scale), one message per send at
timestamp 0. Watch the TP-7's screen: the track 1 volume follows until it stops.

## Open questions

- The TP-7's OS version on the unit that froze (the notes recorded 1.1.11 for earlier measurements), and whether
  a newer OS fixes it.
- The safe rate: 10/s held once; 15 and 20 untested. A freeze is random in time, so "no freeze" needs long runs.
- Whether other modes (`cue`, `off`) or other CCs (no on-screen redraw) behave differently.
- Whether the TX-6 or OP-1 do anything similar (the OP-1 ran the Live plug-in at these rates for long sessions
  without trouble).

## Options, when this is picked up

1. **Report it to teenage engineering** with the table above and `ccflood`. Valid MIDI at 40 messages a second
   should not hang a device.
2. **A per-device rate cap** (a `DeviceCapabilities` field, so it stays data-only): at most N CCs a second per
   parameter to a TP-7, always sending the latest value, in both the app's `AutomationEngine` and the plug-ins'
   `LfoKernel`. The cost is smoothness: 10/s audibly steps a volume sweep, so N should be the highest rate that
   holds.
3. Say so in the TP-7 setup text meanwhile: a fast LFO on a TP-7 can freeze it; replug after a power cycle.
