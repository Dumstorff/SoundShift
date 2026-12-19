SoundShift for Windows
===========================

1. Extract the ZIP to a folder.
2. Open SoundShift.exe.
3. Select your headphones and speakers from the playback device lists.
4. Choose the detection method, return delay and optional volume levels.
5. Select Start monitoring. Settings save automatically on this computer.

After setup, the app starts monitoring automatically when the saved devices are
available. If Windows changes its default playback device outside the app,
monitoring stops and leaves that selection alone. Keep the app open while
monitoring.

Detection
---------
The Arctis Pro Wireless option reads connection status from that model's USB
transmitter. Other headsets can use Windows endpoint availability. This works
when Windows marks the playback device unavailable as the headset turns off.
Some wireless receivers remain available all the time, so those headsets may
need a device-specific detector that this app does not yet support.

Requirements
------------
64-bit Windows with Windows PowerShell 5.1 and .NET Framework 4.x. These are
normally included with Windows. No separate installation is required. The app
is unsigned, so Windows may show a publisher warning.

Settings are stored locally in your Windows account under
%LOCALAPPDATA%\SoundShift\settings.json. They are not included in this ZIP.

ASTRO A40 / MixAmp
-----------------
Select the MixAmp game output or PC headphone jack as Headphones. The ASTRO
device-status option follows Windows playback device availability. The wired A40
can be unplugged while its MixAmp stays connected. If Windows does not report
that change, choose Manual switching and click Switch output in SoundShift.
For USB audio, put the MixAmp in PC mode and connect it by USB.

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

