# Android image resources

Choose an Android project, then click **Import Image Resource** (the photo-plus
icon in the left sidebar). Drop one image into the sheet, or use **Choose Image…**.
Select a **Module**, choose a drawable density directory, edit the resource name
without its extension, review the full destination, then click **Confirm Import**.
No resource is written until confirmation. Cancel leaves the project unchanged.

- Supports PNG, JPEG and WebP; preserves the original bytes and `.9.png` suffix.
- Offers `drawable`, `drawable-ldpi/mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi` and
  `drawable-nodpi`. The initial selection is `drawable-xhdpi`.
- Always targets the selected module's `src/main/res`. Missing directories are
  created at confirmation. Density selection does not resize or convert images.
- Names use lowercase ASCII letters, digits and underscores, without a leading
  digit. Conflicting names, including another extension or a nine-patch, are
  rejected rather than overwritten. Rename and retry.
- Discovers root and nested modules with a Gradle build file and an Android
  manifest/resource directory or a literal applied Android plugin. Generated,
  hidden and symlink directories are excluded. `:app` is selected first when
  available; labels otherwise reflect project-relative directory paths.
- Discovery does not execute Gradle or resolve settings, version catalogs,
  external module mappings or custom source sets. Convention/alias-based
  modules need an existing `src/main/AndroidManifest.xml` or `src/main/res`.
  Filesystem candidates may include modules not enabled by Gradle settings.
- The dedicated drop area does not change terminal file-drop behavior.
- The sheet lists the primary checkout and every linked worktree that currently
  has a running terminal under **Import into**. Choosing one scans that checkout
  and writes into its module; the project in the toolbar, Logcat and design
  reviews stay unchanged. Subdirectories (`app/src`, for example) collapse to
  the checkout root, so they do not add a choice. Arbitrary shell directories
  are no longer offered; switch worktrees with the terminal tree instead. A
  worktree walks up to the nearest Gradle root (`settings.gradle(.kts)`,
  `gradlew` or `.adby.json`) before scanning.

Automated checks: `swift test --filter 'AndroidImageImportTests|ImageResourceImportViewTests|LocalizationTests'`.
The full debug suite ran 306 tests: 305 passed, one opt-in connected-device test
skipped, zero failures. Import tests cover nested modules, all offered densities,
byte-preserving PNG/JPEG/WebP copies, nine-patch naming, conflicts, invalid input,
retry and symlink rejection. Native component rendering covers both languages;
it does not simulate Finder dragging or confirmation clicks.

Manual acceptance: open the sheet from the sidebar, drop a Finder image, change
module/density/name, cancel and reopen, confirm, then verify the destination in
Finder. Also check invalid images, conflicts, English/Chinese and light/dark.
These full-app manual checks have not been run.
