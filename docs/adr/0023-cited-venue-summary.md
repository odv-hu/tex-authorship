# 0023. Cited-venue summary in the editor and the PDF

Status: Accepted
Date: 2026-12-01

Refs #32. Reuses the bibliography discovery of ADR-0014; adds labels to ADR-0022.

## Context

Journal editors look at whether a manuscript engages with their journal, and one quick
signal is how often its reference list cites that journal. Until now, the only way to
check this before submission was to read the bibliography by hand. The issue left three
questions to the owner, who decided them on 2026-12-01:

1. **Home:** the summary belongs in TeX Authorship, even though it is about which venues
   a paper cites rather than who wrote the text. It reuses bibliography discovery and is
   another pre-submission check alongside the counts.
2. **Cited keys in the editor:** a static scan of the source, not the previous run's
   `.aux`/`.bcf`. It needs no compile and works like the bibliography picker.
3. **Output:** both an editor command and a LaTeX command that prints the table.

## Decision

**Editor.** *Authorship: Summarise Cited Venues* finds the main document as the
bibliography picker does (`% !TeX root`, `\documentclass`, workspace roots), follows
its literal `\input`/`\include` graph and reads unsaved buffers first. It collects keys
from the `\cite` family: standard, natbib (`\citep`, `\citet`, `\citealp`, …, starred
and capitalised forms) and biblatex (`\parencite`, `\textcite`, `\autocite`,
`\footcite`, … and multicite forms such as `\cites`), plus `\nocite`. `\nocite{*}`
means every entry. Comments and verbatim material are ignored, and keys produced by
macros are reported as skipped. The report opens as a Markdown document beside the source.

**LaTeX.** `\AuthorshipVenues[<target journal>]` prints the same table. TeX cannot scan
the source, so the LaTeX side takes the keys from the previous run instead: `\citation`
lines in the `.aux` files (following `\@input` for `\include`d files) for BibTeX and
natbib, and `\abx@aux@cite` lines and the `.bcf` file for biblatex. It reads them at
`begindocument/before`, before LaTeX overwrites the `.aux` file. Bibliography files come
from `\bibdata` or the `.bcf` datasources and are found through kpathsea. On the first
run the command prints a placeholder, as the summary does. The table is a plain
`\halign`, so long lists break across pages and columns. The venue column gets the
width the number columns leave over. Like the summary, the block carries the excluded
attribute and never enters attribution counts. Under pdfLaTeX and with `hide` the
command and `\AuthorshipVenueAlias` are consumed and print nothing (ADR-0005).

**Shared rules.** `src/venues.js` and the venue section of `latex/authorship.lua`
implement the same rules, and a test runs both on one fixture and compares the results:

- Only cited entries count. Cited keys missing from the bibliography are warnings.
  Duplicate keys use the first entry, with a warning.
- Venue: `journal`, else `journaltitle` → *Journals*; else `booktitle` →
  *Proceedings and chapters*; else `publisher`, `institution`, `organization` or
  `school` → *Books, standards and other*. Entries with none of these form a
  *No venue given* row.
- Names match ignoring case, whitespace, punctuation, `&` versus "and", and a leading
  "The", after braces and TeX commands are removed. Non-ASCII characters count as
  letters. Journals sharing an ISSN are merged. ISSNs are not used for proceedings,
  because a series ISSN would merge different conferences.
- Abbreviated titles cannot be resolved offline. They stay separate rows unless an
  alias merges them: `\AuthorshipVenueAlias{<alias>}{<canonical>}` in the document,
  which both sides read, or the editor setting `texAuthorship.venues.aliases`.
- Columns: venue, count, share of all cited works, share of journal articles (journals
  only), latest year. A row's name is the alias target if any, otherwise its most
  frequent form. The editor lists the other merged forms. Rows are sorted by count,
  then by name in byte order.
- Target journal: the optional argument of `\AuthorshipVenues`, else the first
  `% authorship-target-journal: <name>` comment, else (editor only) the setting
  `texAuthorship.venues.targetJournal`. It is shown with its rank among cited
  journals (ties share a rank), its count and share, and the count from the last five
  calendar years including the current one (`\year` in LaTeX, so `SOURCE_DATE_EPOCH`
  applies).
- New labels for `\AuthorshipLabel` (ADR-0022): `venues`, `venue`, `cited`, `shareall`,
  `sharejournal`, `latest`, `journals`, `proceedings`, `otherworks`, `novenue`,
  `noentries`, `missing`, `target`, `targetrank`, `targetcited`, `ofjournals`,
  `targetrecent`.

*Remove Authorship from This Document* removes both commands and the target-journal
comment, so the submitted source does not show which journal the paper aimed at.

## Consequences

- The editor and the PDF can disagree when they see different keys. The static scan
  misses citations produced by macros. The `.aux` reflects the last compile and its
  conditionals. Both sides report what they skipped or could not find.
- The LaTeX side sees the target-journal comment only after `\usepackage{authorship}`.
  It looks for the `.aux` and `.bcf` files in `TEXMF_OUTPUT_DIRECTORY`, if set, and
  otherwise in the current directory. Other build directories are not supported.
- biblatex's `.aux`/`.bcf` formats are covered by unit tests on synthetic files; the
  CI TeX installation has no biblatex, so no biblatex document is compiled.
- No network lookups (Crossref, DOI, ISSN registries), no verdict on journal fit or
  policy, and no change to attribution counts or the authorship summary.
- The BibTeX parser exists twice, in JavaScript and Lua. The comparison test keeps
  them in step.
