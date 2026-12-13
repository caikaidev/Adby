# Bundled terminal fonts

Unmodified upstream TTF files, including Regular, Bold, Italic and BoldItalic.
They are registered with Core Text at process scope and are not installed into
the user's font library. No network access is needed at runtime.

| Family | Pinned upstream version | Source directory | License |
|---|---|---|---|
| JetBrains Mono | v2.304 | https://github.com/JetBrains/JetBrainsMono/tree/v2.304/fonts/ttf | SIL Open Font License 1.1, see `JetBrainsMono/OFL.txt` |
| Hack | v3.003 | https://github.com/source-foundry/Hack/tree/v3.003/build/ttf | MIT and Bitstream Vera, see `Hack/LICENSE.md` |

Copyright notices and complete licenses ship alongside the fonts in the app's
`Adby_Adby.bundle/Fonts` resource directory. These licenses apply to the fonts
independently of Adby's software license.

SHA-256 of the upstream binaries:

```text
a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f  JetBrainsMono-Regular.ttf
5590990c82e097397517f275f430af4546e1c45cff408bde4255dad142479dcb  JetBrainsMono-Bold.ttf
9d0a1f7a708e6af183f1193b7e81d40da294f5c67682c085d8401c60aac8ded4  JetBrainsMono-Italic.ttf
4039d5ce0ed225bf9c8b2c8c6436290ae2f356b7e90d70fa666227238324aa3b  JetBrainsMono-BoldItalic.ttf
15f55cc0c85a2988d2b4b3a8cdb5d77fdfbaf319e1bb5309d725db9818fb7125  Hack-Regular.ttf
5bbf531eff7f8a0c2559c9a0656718e2828a012a9b1f60b5f54006d59a4de8d4  Hack-Bold.ttf
096fb67a2b85f3c866e9cb3e965b27c2c10b977315f4d3d7f095674be35091c1  Hack-Italic.ttf
64f74a079700b7dfe128551a1e28875d5ba980971e55f5e0f0596e37bdc6a6bc  Hack-BoldItalic.ttf
```
