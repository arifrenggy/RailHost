# UI smoke test with Android CLI apksim (x86_64)

CI builds a test-only x86_64 debug APK (`railhost-x64-ui-test-apk`
artifact, job `build-x64-ui-test`). It is never released to users.
The Ubuntu rootfs is ARM64, so PRoot/deploy/tunnel cannot run in
this variant; it proves UI rendering, navigation, and app logic on
an x86_64 host without an emulator.

## Run

Requires Android CLI with the apksim pack and a host EGL/GLES
implementation (Mesa llvmpipe works, surfaceless).

```bash
export ANDROID_CLI_APKSIM=1
android --no-metrics apksim app-x86_64-debug.apk -- \
  --headless --instance railhost-ui-test --timeout 70
android --no-metrics apksim ctl railhost-ui-test dump-views
android --no-metrics apksim screenshot railhost-ui-test shot.png
android --no-metrics apksim input railhost-ui-test tap 540 1200
android --no-metrics apksim logcat railhost-ui-test
android --no-metrics apksim ctl railhost-ui-test quit
```

If the host has no `libEGL.so.1`, extract Mesa/libglvnd packages
into a private folder (no system install) and point
`LD_LIBRARY_PATH` and `__EGL_VENDOR_LIBRARY_FILENAMES` at them.

## Known limits in apksim

- First-run screen renders; PRoot execution reports unavailable
  because apksim does not extract `libproot.so` to a runnable
  nativeLibraryDir path. Engine proof stays on a real ARM64 phone.
- Battery-optimization settings intent is not resolved (no SystemUI).
