# Notices for ZeppProtocol

This package speaks the Amazfit Helio Strap's Zepp OS Bluetooth protocol. It is copied from another
project and keeps that project's terms. NOOP's own copyright line does not cover it.

## OpenCircuit

Copied from [OpenCircuit](https://github.com/perezjuanj/OpenCircuit) by Juan Perez, under the
PolyForm Noncommercial License 1.0.0: <https://polyformproject.org/licenses/noncommercial/1.0.0>

Required line, kept as a plain-text line on its own:

Required Notice: Copyright (c) 2026 Juan Perez (https://github.com/perezjuanj/OpenCircuit)

What was taken, all from `ios/OpenCircuitKit/`:

- `Sources/ZeppKit/`: framing, authentication, history fetch and record decoding
- `Sources/ZeppAccountKit/`: the one-time auth-key lookup (`ZeppAccountKeyLookup.swift`,
  `URLSessionZeppTransport.swift`)
- `Sources/ZeppKitTesting/FakeZeppDevice.swift`, `Tests/ZeppKitTests/` and `Tests/ZeppAccountKitTests/`

What was changed:

- The modules `ZeppKit` and `ZeppAccountKit` were merged into one package and module, `ZeppProtocol`,
  with its own `Package.swift`.
- `FakeZeppDevice.swift` moved into the test target.
- The tests' imports, and the source path one test reads, use the new module name.
- The files under `Sources/ZeppProtocol/` were copied unmodified. Their comments therefore still name
  OpenCircuit and documents in its repository, such as `docs/THIRD_PARTY_NOTICES.md` (the huami-token
  notice from that file is reproduced below).

### OpenCircuit before 2026-10-04 (MIT)

OpenCircuit was published under the MIT License until 2026-10-04. Code contributed while it was
MIT-licensed was contributed under these terms, and copies obtained under them stay under them:

```
MIT License

Copyright (c) 2026 Juan Perez

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## huami-token

`ZeppAccountKeyLookup.swift`, with its transport `URLSessionZeppTransport.swift`, is a Swift port of the
Zepp sign-in and device-list requests in [huami-token](https://codeberg.org/argrento/huami-token) by
Kirill Snezhko (`huami_token/zepp.py`, `constants.py`, `helpers.py` at commit `1b32658`). OpenCircuit
states that it made the port with the author's permission.

```
MIT License

Copyright (c) 2020-2025 Kirill Snezhko

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## tiny-ECDH-c

`B163.swift` is a Swift port of [tiny-ECDH-c](https://github.com/kokke/tiny-ECDH-c) by kokke (`ecdh.c`,
commit `a6095d6`), which is released into the public domain under the Unlicense
(<http://unlicense.org>). The file's header lists the differences.
