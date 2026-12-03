# VST3 MIDI-out probe (throwaway)

Step E2 of "op1 lfo hero in Ableton Live" in `notes/PLANS.md`. A silent VST3 instrument that sends
CC `20+ch` = `ch*30 + step` on MIDI channels 1-4 once a second. Used to see whether Live keeps the
channels when it routes the plug-in's MIDI out to a hardware port. **Not a product; never ship it.**
Its codes (`Arlx` / `Prbe`) are deliberately not the real plug-in's frozen `Arln` / `olfh`.

```bash
cd tools/vst3-probe
cmake -S . -B build -G Xcode          # fetches JUCE 8.0.6 into build/_deps
cmake --build build --config Release  # copies the .vst3 to ~/Library/Audio/Plug-Ins/VST3
```

Then in Live: Settings → Plug-Ins → turn on VST3 System Folders → Rescan. Steps E3-E4 in PLANS.md.
