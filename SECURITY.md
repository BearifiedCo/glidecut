# Privacy and security

## Report a concern

Report security vulnerabilities privately through [GitHub private vulnerability reporting](https://github.com/BearifiedCo/glidecut/security/advisories/new), our primary reporting channel. As an alternative for security reports only, email [security@glidecut.app](mailto:security@glidecut.app); if you cannot reach us by email, use GitHub. Leave vulnerability details out of public issues and other contact requests.

Include the Glidecut version, macOS version, a short description of the impact and the smallest steps that reproduce it with fictional content. Describe which permissions and inputs were enabled. Remove usernames, paths, device IDs and window titles from diagnostics. Keep real recordings, credentials and raw logs out of public issues and patches.

## Protect a recording

- Enable only the inputs you need. A microphone meter or camera preview can use a live device before you press **Start recording**. Turn the input off when you finish checking it.
- Before recording a display, close private windows and silence notifications. When capturing a window, other sounds from the same application may be included.
- Treat the entire recording set in `~/Movies/Glidecut/` as private. The screen MOV can contain audio. The separate camera MOV includes the full frame and can start before screen capture. The JSON files can reveal cursor positions, clicks and camera timing.
- With **Live on screen** on a picker display, the camera is permanently included in the screen movie. Use **Edit later** for a separate camera file.
- Trimming and hiding a separate camera overlay change the rendered result. The originals remain intact. Watch and listen to the finished MP4 before sharing it.
- If capture appears to continue after stopping, quit the app, check the macOS capture indicators and report what you observed. Keep any resulting private files local.

## Review a source package

A release candidate includes synthetic screen and camera examples. The packaging script checks the exact asset bytes, copies only listed files and scans text for several common forms of private data. A person should still review the package before distribution. See the [release checklist](docs/Release.md).
