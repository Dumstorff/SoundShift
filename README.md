# SoundShift

Your sound, wherever you need it.

SoundShift is a Windows desktop app with a graphical settings window
for switching between playback devices. The interface uses a soft color palette,
rounded cards, and clear status feedback.

## Run it

Double-click [SoundShift.exe](SoundShift.exe). It opens the settings
window without a command prompt. Choose a headphone
playback device and a speaker playback device from the computer's active outputs,
edit the delay or volume options. Monitoring starts automatically when the saved
devices are available. If a device is missing, select the outputs and start
monitoring manually. There is no save button: settings save automatically and
changes made while monitoring take effect immediately. Settings are stored under
your local app data folder. Use the Dark mode button to switch themes. Your
theme preference is saved automatically. Existing AutoAudioSwitch settings
are read on first launch if no SoundShift settings exist yet.

## Distribution and rebuilding

The x64 executable embeds the application script. You can copy `SoundShift.exe`
to another Windows x64 computer with Windows PowerShell 5.1 and .NET Framework 4.x
installed. The executable is unsigned, so Windows may display a publisher warning.

To rebuild after editing the script, run [Build SoundShift.ps1](Build%20SoundShift.ps1)
with Windows PowerShell. The build uses the .NET Framework compiler and the
Windows PowerShell assembly installed on the computer. The launcher source is
[SoundShift.Launcher.cs](SoundShift.Launcher.cs).

## Settings

- **Headphones / Speakers:** Any active Windows playback endpoints.
- **Return delay:** Seconds to wait after the headset reports off. The current
  default is 20 seconds.
- **Headset detection:** The Arctis Pro Wireless HID status query, or Windows
  endpoint availability for other headsets, including an ASTRO A40/MixAmp option. Endpoint availability only works
  when Windows changes that endpoint's state as the headset turns off.
- **Volume:** Optional per endpoint volume levels. Volume changes are off by
  default; enable the checkbox beside each level to apply it when switching.
  Drag the full-width slider, click its track, or type a percentage from 0 to 100.
- **Manual output changes:** If the default Windows playback device changes
  outside SoundShift while monitoring, monitoring stops and leaves that
  device selected.

The Arctis Pro Wireless transmitter stays connected over USB when the headset
is off, so the app checks the transmitter's HID connection status in that mode.
The polling command reads status and does not change headset settings. For other
headsets, the generic endpoint mode is available, though some receivers also
remain active while their headset is powered off.

The UI and audio switching use Windows PowerShell and built-in Windows audio
interfaces. The executable embeds the script and requires Windows PowerShell
5.1 and .NET Framework 4.x.

## ASTRO A40 and MixAmp

The A40 is wired. Select the MixAmp game output (or your PC's headphone jack)
as Headphones, then choose ASTRO A40 / MixAmp for device-status monitoring.
This detects changes Windows reports for the selected output. A MixAmp can stay
connected even when the headset cable is unplugged. In that case choose Manual
switching and use Switch output in SoundShift. For a USB MixAmp, put it in PC
mode and connect its USB cable. Optical setups may use the PC's optical output.

ASTRO A50
---------
Select the A50 Game playback output where available. Windows device-status mode
works when the base's USB audio endpoint changes availability. A powered base
may remain visible while the headset is off. For Gen 5 only, the experimental
dock option switches to speakers after the return delay when the headset is
docked, and to headphones when lifted. It cannot determine whether an undocked
headset is powered off. Use Manual switching if that behavior suits you better.
Gen 5 dock detection requires USB access to the base and has not been tested
on physical A50 hardware by the project author.


## Publishing updates to friends

SoundShift checks a public GitHub repository's latest published release when it
starts. Friends can also select Check for updates. When a newer version exists,
SoundShift offers to download, install, and restart the app. Their settings stay in their Windows
local app data folder.

### One-time setup

1. Create a public GitHub repository for SoundShift.
2. Set `Repository` in `SoundShift.Release.json` to `owner/repository`.
   Leave it blank to disable online checks. Private repositories are not
   supported by this update checker.
3. Set `Version` to a three-part number such as `1.0.0`.
4. Run `Build Release.ps1` in Windows PowerShell.
5. Publish a GitHub release with the matching tag `v1.0.0` and attach
   `releases/SoundShift-Windows-v1.0.0.zip`.
6. Send friends that ZIP or the release link. Older builds without the
   repository setting cannot discover updates.

### Each update

1. Make your changes and increase `Version` in `SoundShift.Release.json`.
2. Run `Build Release.ps1`.
3. Publish a new GitHub release with the matching version tag, then attach
   the ZIP from `releases`.
4. Friends can accept and install the update from their app.

The release builder refreshes the original `SoundShift.exe` and the current
`SoundShift-Windows.zip`, and produces a versioned ZIP under `releases`.
It does not upload anything. Existing versioned releases are preserved unless
you explicitly use `-Force`.


Diagnostics
-----------
Open Diagnostics in the title bar, select Run checks, then review the report.
Use Share to GitHub to open a public issue draft, then sign in and submit it. You can also use Copy report or Save as text to share privately. You can
edit the report first. It includes device names, current settings and recent
status messages. Device names may contain personal labels, so review them
before sharing. Reports stay local until you share them.

GitHub sharing opens a draft in your browser. Review the report before selecting
Submit new issue. Submitted issues are public. Long reports are copied to the
clipboard so you can replace the draft excerpt with the full text.

One click updates
------------------
When SoundShift finds a newer release, choose Download, install, and restart.
The ZIP checksum is checked before the app is replaced. Your settings stay in
your local Windows account. Existing SoundShift 1.1.x installations need to
install version 1.2.0 manually once. Later versions can update in the app.

