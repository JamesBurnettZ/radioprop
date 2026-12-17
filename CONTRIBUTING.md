# Contributing to RadioProp

Thanks for helping. Bug reports, ideas and code are all welcome.

## Reporting a bug

Open an [issue](https://github.com/JamesBurnettZ/radioprop/issues/new/choose) with:

- your system (Windows, macOS or Linux distribution) and RadioProp version;
- what you did, what you expected and what happened;
- a screenshot if it helps. **Turn on *Hide GPS coordinates*** (View tab) first if you
  don't want to share where your stations are.

For a wrong-looking result, please include the band, the two stations' radio
settings and the map you used. Remember that results are estimates: a single
real-world reading that differs is not necessarily a bug.

## Changing the code

1. Fork the repository and create a branch.
2. Build the native library and run the test suite. See [docs/BUILDING.md](docs/BUILDING.md):

   ```sh
   native/build.sh test bin/libradioprop_native.so
   godot --headless --path . --import
   godot --headless --path . -s tests/run_tests.gd
   ```

3. Add or update tests for model changes. Every formula should cite its source
   (ITU-R recommendation, FCC rule, NTIA report) in a comment and on the *Methods*
   page.
4. Open a pull request. GitHub Actions builds and tests it on every platform.

### Style

- GDScript: tabs, static types, `snake_case`; follow the existing files.
- C++: C++17, tabs, no exceptions. New native classes go in `native/src/model.hpp`.
- Leave `native/itm/` exactly as NTIA published it.
- Keep user-facing text plain and short, in US units (miles, feet).

## License

By contributing, you agree that your contribution is licensed under the
[GNU General Public License v3.0 or later](LICENSE).
