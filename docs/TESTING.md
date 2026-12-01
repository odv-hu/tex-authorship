# Reliability checks

Use Node.js 22. Install locked dependencies with `npm ci`, then run:

```sh
npm test
npm run check
npm run check:release
python3 -B -m unittest discover -s test -p '*_test.py'
npm run test:integration
git diff --check
```

The release validator checks package.json, both lockfile root versions, the LaTeX
version/date, publisher and a dated CHANGELOG.md section with entries for the
version, without changing files. Pass an intended tag with
`npm run check:release -- vMAJOR.MINOR.PATCH` to enforce an exact match.

## Actual VS Code extension host

`test:integration` downloads VS Code 1.100.0 (the minimum supported version) into a
temporary cache. Set `VSCODE_TEST_VERSION=stable` to test the current stable release,
or `VSCODE_TEST_EXECUTABLE` to use a specific test executable. Linux CI uses Xvfb.

Each run uses a temporary workspace, settings profile, extension directory and
TEXMFHOME. Automatic LaTeX installation is disabled. It does not install into the
normal editor profile or personal TeX tree. The runner prints its retained log path.

Besides unmark, undo/redo, stale reviews, colour providers and highlighting, the suite
runs the interactive flows with injected answers: the test replaces the quick pick,
open dialog and message functions and sets the clipboard itself. Covered are normal
paste, *Paste as…* as an author, as the owner and cancelled, *Mark Selection* with an
author and cancelled, and the bibliography picker (search fields, a missing `.bib`, a
duplicate key, choosing other files, reassigning and removing a source). A paste option
is chosen without the mouse in two ways, and the exact output is checked: through the
`editor.pasteAs.preferences` setting, and through `editor.action.pasteAs` with the
option's kind. The second needs VS Code 1.101 or later, because 1.100 drops the requested
kind before the paste arrives; on 1.100 the step is skipped and logged (#30). The
paste-options button itself stays manual.

Automated coverage: actual unmark and undo/redo commands; document-change events,
stale-review diagnostics and review removal; document colour providers and colour
presentations; theme changes and highlighting toggles. Theme smoke tests do not
establish visual readability. Interactive pickers and clipboard flows still need
manual coverage; mocked command tests remain useful alongside this suite.

## Cited-venue summary

`test/venues.test.js` covers the citation scan, name normalisation, aliases, ISSN
merging, the target journal and the editor report (through a mocked VS Code API) on the
fixture project in `test/venues/`. When `texlua` is installed, it also runs the venue code
of `latex/authorship.lua` through `test/venues-driver.lua` and checks that it gives the
same table as `src/venues.js`, and that it reads keys and bibliographies from BibTeX and
biblatex `.aux`/`.bcf` files (synthetic ones; no biblatex document is compiled). The PDF
runner compiles the fixture with BibTeX and checks the printed table, the first-run
placeholder, unchanged attribution counts, `hide`/pdfLaTeX output and a long
two-column list.

## PDF regression runner

Install LuaLaTeX, pdfLaTeX, the publisher classes (`texlive-publishers` on Debian and
Ubuntu) and Poppler (`pdftoppm`), plus Python dependencies:

```sh
python3 -m pip install -r test/pdf-requirements.txt
npm run test:pdf
```

Use a virtual environment if required by your Python installation. Alternatively,
run `python3 test/pdf-regression.py --output /path/to/empty/directory`.
The runner copies the working package into an isolated temporary directory and uses
its own TeX cache. Logs, PDFs and PNG previews remain there for diagnosis.

It compares review metadata with the same document without review metadata,
checking glyph positions and attribution counts across ordinary, gradient,
citation-emphasis, natbib, hidden, pdfLaTeX and package-free variants. It also checks
stale warnings, review legends, footnotes, nested/included multi-page passages,
floats and full-width-summary counts. Review progress counts must reconcile with the
AI-origin words, keep a nested passage in its own state, and appear only with review
metadata or the explicit `\AuthorshipReviewProgress` command. After only two runs the
summary table must already show the final counts, so first-run placeholders stay out
of the counts. Localised labels must replace every English label without changing the
counts. Explicit `\textcolor` inside a passage must keep its colour across line and page
breaks, in solid and gradient mode. Comparisons stay within the same citation mode:
bold citation styling may legitimately change wrapping. These are semantic and
geometry checks, not pixel-perfect visual snapshots or a journal word-count audit.
Reviewer bars are checked in the left margin in the reviewer's colour (single for
reviewed, double for revised, short when changed since review, none on owner lines),
and each legend swatch must have the colour of the reviewer it names. Reference
passages with `% authorship-source:` metadata must keep glyphs and counts. Two-column
`article`, `elsarticle` (from `texlive-publishers`) and two-sided `report` repeat the
geometry and count comparison, and their full-width summary must span `\textwidth`,
on a fresh page in the two-column case. When a check fails, the runner writes a PNG
preview of every PDF built so far next to it; CI uploads them as the
`pdf-regression` artifact.

## Manual visual and interaction checklist

Before a release changing editor or PDF presentation:

- Test light and dark themes, word wrap on/off, long lines and nested passages.
  Unreviewed, Reviewed, Revised and stale passages must have readable tints/labels
  and no editor borders around text or wrapped lines.
- Mark and unmark passages, change reviewers, undo/redo, and toggle highlighting.
- Exercise normal paste options and explicit paste; select, search, cancel and
  reassign bibliography sources, including missing files and duplicate keys.
- Inspect rendered PDF previews: reviewer bars/legend, ordinary and hidden output,
  standard/natbib citations, footnotes and multi-page content. Check full-width
  summaries in single- and two-column documents and narrow margins.
- Record editor/TeX versions, tested cases and any failures. A passing command or
  unchanged glyph position alone is not proof that colours or bars look correct.

## CI and archive inspection

`checks.yml` runs unit/type/version checks, extension-host tests on minimum and
stable VS Code, and the PDF runner. It retains PDF previews/logs and failed editor
logs as Actions artifacts. The release workflow invokes these checks for its tag
before packaging and validates the resulting archives before publishing.

Run `python3 scripts/verify-artifacts.py dist` for locally built release pairs.
It checks archive contents, metadata, normal release channel and bundled sources
against this checkout. Use the exact intended source checkout; timestamp differences
between ZIP builds are not considered source differences. See [RELEASING.md](RELEASING.md).
