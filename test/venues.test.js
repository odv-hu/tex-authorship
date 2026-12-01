'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const path = require('path');
const B = require('../src/bibliography');
const V = require('../src/venues');

const dir = path.join(__dirname, 'venues');
const read = async (/** @type {string} */ file) => fs.readFileSync(file, 'utf8');

/** Discover, scan and summarise the fixture project the way the editor command does. */
async function fixtureSummary(options = {}) {
  const root = path.join(dir, 'main.tex');
  const found = await B.discover(root, read);
  const entries = found.bibs.flatMap(file => B.parseBib(fs.readFileSync(file, 'utf8'), file).entries);
  const keys = [], warnings = []; let all = false, target, aliases = {};
  for (const file of found.visited) {
    const raw = fs.readFileSync(file, 'utf8'), clean = B.cleanTex(raw), c = V.citedKeys(clean), cmd = V.venueCommands(clean);
    for (const k of c.keys) if (!keys.includes(k)) keys.push(k);
    all ||= c.all; warnings.push(...c.warnings);
    target ??= V.targetComment(raw) ?? cmd.target;
    Object.assign(aliases, cmd.aliases);
  }
  return {found, summary: V.summarise(entries, {keys, all}, {target, aliases, currentYear: 2026, ...options})};
}

/** @param {any[]} rows */
const brief = rows => rows.map(r => [r.name, r.count, r.latest, r.recent]);

test('parseBib keeps entry type and resolved venue fields without changing the picker shape', () => {
  const [e] = B.parseBib('@string{j = "Energy"}\n@Article{k, journal = j # { and Buildings}, issn={0378-7788}}').entries;
  assert.equal(e.type, 'article');
  assert.equal(e.fields?.journal, 'Energy and Buildings');
  assert.deepEqual(Object.keys(e), ['key', 'author', 'year', 'title', 'file', 'line']);
});

test('citation scan: standard, natbib, biblatex, multicite, nocite, comments and macros', () => {
  const text = B.cleanTex(String.raw`
\cite{a, b} \cite[p.~2]{c} \citep[see][]{d} \citet*{e} \Citealp{f} \citeauthor{g}
\parencite[3]{h} \textcite{i} \autocite[{x}]{j} \footcite{k} \cites(pre)(post)[1]{l}[2]{m} \Textcites{n}{o}
% \cite{commented}
\citestyle{aa} \defcitealias{p}{Alias} \bibliographystyle{plain} \nocite{q}
\cite{\macrokey} \cite{a}`);
  const r = V.citedKeys(text);
  assert.deepEqual(r.keys, ['a','b','c','d','e','f','g','h','i','j','k','l','m','n','o','q']);
  assert.equal(r.all, false);
  assert.equal(r.warnings.length, 1);
  assert.equal(V.citedKeys('\\nocite{*}').all, true);
  assert.equal(V.citedKeys('\\cite{*}').all, false);
});

test('target journal and aliases come from magic comments and package commands', () => {
  assert.equal(V.targetComment('x\n  %  authorship-target-journal:  Energy and Buildings  \n'), 'Energy and Buildings');
  assert.equal(V.targetComment('% authorship-target: x'), undefined);
  const c = V.venueCommands(String.raw`\AuthorshipVenues[Applied Energy] \AuthorshipVenueAlias{Appl. {E}nergy}{Applied Energy} \AuthorshipVenues`);
  assert.equal(c.target, 'Applied Energy');
  assert.deepEqual(c.aliases, {'Appl. {E}nergy': 'Applied Energy'});
});

test('name normalisation: case, whitespace, punctuation, ampersand, leading The', () => {
  for (const name of ['Building and Environment', 'building  & environment', 'The Building and Environment', 'Building \\& Environment', '{Building} and {E}nvironment.'])
    assert.equal(V.nameKey(name), 'building and environment', name);
  assert.equal(V.nameKey('J. Build. Eng.'), 'j build eng');
  assert.equal(V.nameKey('Épités–Építészettudomány'), 'épités–építészettudomány');
  assert.notEqual(V.nameKey('Theory and Practice'), V.nameKey('ory and Practice'));
});

test('fixture project: discovery through \\input and \\include, grouped venue table', async () => {
  const {found, summary: s} = await fixtureSummary();
  assert.equal(found.visited.size, 3);
  assert.equal(s.total, 14);
  assert.equal(s.journalTotal, 8);
  assert.deepEqual(s.missing, ['ghost']);
  assert.deepEqual(brief(s.groups.journal), [
    ['Building and Environment', 4, 2024, 3],
    ['Energy and Buildings', 2, 2021, 0],
    ['Journal of Building Engineering', 2, 2025, 1],
  ]);
  assert.deepEqual(s.groups.journal[0].forms, ['Building & Environment', 'The Building and Environment', 'Bldg. Environ.']);
  assert.deepEqual(s.groups.journal[0].issns, ['0360-1323']);
  assert.equal(s.groups.journal[0].share, 4 / 14);
  assert.equal(s.groups.journal[0].journalShare, 0.5);
  assert.deepEqual(brief(s.groups.proceedings), [['Proceedings of Building Simulation 2023', 2, 2023, 2]]);
  assert.deepEqual(brief(s.groups.other), [
    ['International Organization for Standardization', 2, 2017, 0],
    ['Springer', 1, 2015, 0],
    [V.NO_VENUE, 1, 2010, 0],
  ]);
  assert.equal(s.groups.other[0].journalShare, null);
  assert.deepEqual({...s.target, row: undefined}, {name: 'Building and Environment', count: 4, rank: 1, of: 3, recent: 3, journalShare: 0.5, row: undefined});
  assert.ok(s.groups.journal[0].target);
});

test('without aliases abbreviated titles and acronyms stay separate rows', async () => {
  const {summary: s} = await fixtureSummary({aliases: {}});
  assert.deepEqual(s.groups.journal.map(r => r.name), ['Building and Environment', 'Energy and Buildings', 'J. Build. Eng.', 'Journal of Building Engineering']);
  assert.deepEqual(s.groups.other.map(r => r.name), ['International Organization for Standardization', 'ISO', 'Springer', V.NO_VENUE]);
});

test('nocite{*} includes every entry; missing and duplicate keys are warnings', () => {
  const entries = B.parseBib(String.raw`
@article{x, journal={Energy}, year=2020}
@article{y, journal={Solar Energy}, year=2001}
@article{x, journal={Other}}`).entries;
  const s = V.summarise(entries, {keys: ['zz'], all: true}, {currentYear: 2026});
  assert.equal(s.total, 2);
  assert.deepEqual(s.missing, ['zz']);
  assert.equal(s.warnings.length, 1);
  assert.match(s.warnings[0], /Duplicate key x/);
  assert.deepEqual(s.groups.journal.map(r => [r.name, r.count]), [['Energy', 1], ['Solar Energy', 1]]);
});

test('target ranking ties, uncited target, alias target and rank of a smaller journal', () => {
  const entries = B.parseBib(String.raw`
@article{a, journal={A}, year=2026} @article{b, journal={A}, year=2010}
@article{c, journal={B}, year=2026} @article{d, journal={B}, year=2021}
@article{e, journal={C}, year=2022} @book{f, publisher={P}}`).entries;
  const cited = {keys: ['a','b','c','d','e','f'], all: false};
  const tie = V.summarise(entries, cited, {target: 'b', currentYear: 2026}).target;
  assert.deepEqual([tie?.rank, tie?.of, tie?.count, tie?.recent], [1, 3, 2, 1]);
  const small = V.summarise(entries, cited, {target: 'C', currentYear: 2026}).target;
  assert.deepEqual([small?.rank, small?.journalShare], [3, 0.2]);
  const none = V.summarise(entries, cited, {target: 'Energy', currentYear: 2026}).target;
  assert.deepEqual([none?.rank, none?.count, none?.name], [null, 0, 'Energy']);
  const viaAlias = V.summarise(entries, cited, {target: 'Journal A', aliases: {'Journal A': 'A'}, currentYear: 2026}).target;
  assert.equal(viaAlias?.rank, 1);
  // A publisher with the target's name is not a journal match.
  assert.equal(V.summarise(entries, cited, {target: 'P', currentYear: 2026}).target?.rank, null);
});

test('ISSN merges journals only; proceedings sharing a series ISSN stay apart', () => {
  const entries = B.parseBib(String.raw`
@article{a, journal={Long Name}, issn={1234-567x}} @article{b, journal={L. N.}, issn={1234567X, 9999-0000}}
@inproceedings{c, booktitle={Conf 1}, issn={1111-2222}} @inproceedings{d, booktitle={Conf 2}, issn={1111-2222}}`).entries;
  const s = V.summarise(entries, {keys: ['a','b','c','d'], all: false}, {currentYear: 2026});
  assert.deepEqual(s.groups.journal.map(r => [r.name, r.count, r.issns]), [['Long Name', 2, ['1234-567X', '9999-0000']]]);
  assert.equal(s.groups.proceedings.length, 2);
});

test('Markdown report: target line, groups, shares, warnings and pipes escaped', async () => {
  const {summary} = await fixtureSummary();
  const md = V.toMarkdown(summary, {root: 'main.tex', scanned: 3});
  assert.match(md, /^# Cited venues\n\nMain document: `main.tex` · 14 cited works found in the bibliography · 1 cited key missing · 3 TeX files scanned/);
  assert.match(md, /\*\*Target journal:\*\* Building and Environment — rank 1 of 3 journals, 4 cited \(50\.0 % of journal articles\), 3 from 2022–2026\./);
  assert.match(md, /## Journals \(8\)\n\n\| Venue \| Cited \| Share of all \| Share of journal articles \| Latest \| Merged forms \|/);
  assert.match(md, /\| \*\*Building and Environment\*\* \(target\) \| 4 \| 28\.6 % \| 50\.0 % \| 2024 \| Building & Environment; The Building and Environment; Bldg\. Environ\. \|/);
  assert.match(md, /## Proceedings and chapters \(2\)/);
  assert.match(md, /## Books, standards and other \(4\)/);
  assert.match(md, /- Cited but not in the bibliography: ghost/);
  const piped = V.toMarkdown(V.summarise(B.parseBib('@article{a, journal={A | B}}').entries, {keys: ['a'], all: false}, {target: 'Z', currentYear: 2026}));
  assert.match(piped, /\| A \\\| B \|/);
  assert.match(piped, /Z — not cited \(1 journal cited\)/);
  assert.doesNotMatch(piped, /Merged forms/);
  assert.match(V.toMarkdown(V.summarise([], {keys: [], all: false})), /No cited entries were found/);
});

/** venueReport through a mocked VS Code API; files are unsaved editor buffers. */
function report(files, active, settings = {}, choices = [], candidates = []) {
  const warnings = [];
  const vm = require('node:vm');
  const documents = Object.entries(files).map(([file, text]) => ({uri: {scheme: 'file', fsPath: file}, getText: () => text}));
  const vscode = {
    RelativePattern: class {}, Uri: {file: fsPath => ({fsPath})},
    workspace: {textDocuments: documents, getWorkspaceFolder: () => ({uri: {fsPath: '/paper'}}), findFiles: async () => candidates.map(fsPath => ({fsPath})),
      asRelativePath: p => p.replace('/paper/', ''), fs: {stat: async () => { throw Error('missing'); }}},
    window: {showWarningMessage: async m => warnings.push(m), showQuickPick: async items => { const pick = choices.shift(); return items.find(i => i.file === pick); }},
  };
  const context = {module: {exports: {}}, Buffer, require: name => name === 'vscode' ? vscode : require(name.startsWith('.') ? path.resolve(__dirname, '../src', name) : name)};
  vm.runInNewContext(fs.readFileSync(path.resolve(__dirname, '../src/references.js'), 'utf8'), context);
  return {run: () => context.module.exports.venueReport(documents.find(d => d.uri.fsPath === active), settings), warnings};
}

test('editor report: root from an included file, unsaved buffers, target and alias precedence', async () => {
  const bib = '@article{a, journal={Energy and Buildings}, year=2024}\n@article{b, journal={Appl. Energy}, year=2020}\n@article{c, journal={Applied Energy}, year=2019}';
  const files = {
    '/paper/main.tex': '\\documentclass{article}\n\\AuthorshipVenues[Energy and Buildings]\n\\input{sec}\n\\bibliography{refs}',
    '/paper/sec.tex': '% !TeX root = main.tex\n\\cite{a,b,c,zz}',
    '/paper/refs.bib': bib,
  };
  const md = await report(files, '/paper/sec.tex', {targetJournal: 'Applied Energy', aliases: {'Appl. Energy': 'Applied Energy'}}).run();
  assert.match(md, /Main document: `main\.tex` · 3 cited works found in the bibliography · 1 cited key missing · 2 TeX files scanned/);
  assert.match(md, /\*\*Target journal:\*\* Energy and Buildings — rank 2 of 2/);
  assert.match(md, /\| Applied Energy \| 2 \|/);
  assert.match(md, /Cited but not in the bibliography: zz/);
  const both = {...files, '/paper/sec.tex': '% !TeX root = main.tex\n% authorship-target-journal: Applied Energy\n\\cite{a,b,c}'};
  assert.match(await report(both, '/paper/main.tex').run(), /\*\*Target journal:\*\* Energy and Buildings — rank 1 of 3/);
  const comment = await report({...both, '/paper/main.tex': both['/paper/main.tex'].replace('[Energy and Buildings]', '')}, '/paper/main.tex', {targetJournal: 'Energy and Buildings'}).run();
  assert.match(comment, /\*\*Target journal:\*\* Applied Energy — rank 1 of 3/);
  const setting = await report({...files, '/paper/main.tex': files['/paper/main.tex'].replace('\\AuthorshipVenues[Energy and Buildings]', '')}, '/paper/main.tex', {targetJournal: 'Energy and Buildings'}).run();
  assert.match(setting, /\*\*Target journal:\*\* Energy and Buildings — rank 1 of 3/);
});

test('editor report: missing bibliography warns, ambiguous root can be cancelled', async () => {
  const md = await report({'/paper/main.tex': '\\documentclass{article}\\cite{a}\\bibliography{gone}'}, '/paper/main.tex').run();
  assert.match(md, /Cannot read gone\.bib/);
  assert.match(md, /Cited but not in the bibliography: a/);
  const none = await report({'/paper/main.tex': '\\documentclass{article}\\cite{a}'}, '/paper/main.tex').run();
  assert.match(none, /No \\bibliography or \\addbibresource declaration/);
  const files = {'/paper/a.tex': 'Text', '/paper/one.tex': '\\documentclass{article}\\input{a}', '/paper/two.tex': '\\documentclass{article}\\input{a}'};
  const cancelled = report(files, '/paper/a.tex', {}, [undefined], ['/paper/one.tex', '/paper/two.tex']);
  assert.equal(await cancelled.run(), undefined);
  assert.equal(cancelled.warnings.length, 0);
});

// The LaTeX command (latex/authorship.lua) implements the same rules; compare both on the fixture.
const {spawnSync} = require('node:child_process');
const texlua = spawnSync('texlua', ['-v']).status === 0;
const lib = path.resolve(__dirname, '../latex/authorship.lua'), driver = path.join(__dirname, 'venues-driver.lua');
/** @param {string[]} args */
const lua = args => {
  const r = spawnSync('texlua', [driver, args[0], lib, ...args.slice(1)], {encoding: 'utf8'});
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim().split('\n').map(line => line.split('\t'));
};
/** JS summary in the driver's line format. */
function jsLines(s) {
  const lines = [['total', String(s.total), String(s.journalTotal)], ['missing', s.missing.join(',')]];
  for (const g of ['journal', 'proceedings', 'other']) for (const r of s.groups[g])
    lines.push(['row', g, r.name, String(r.count), r.latest === null ? '' : String(r.latest), String(r.recent), r.target ? '1' : '0', r.forms.join(';')]);
  if (s.target) lines.push(['target', s.target.name, String(s.target.count), s.target.rank === null ? '' : String(s.target.rank), String(s.target.of), String(s.target.recent)]);
  return lines;
}

test('LaTeX and editor produce the same venue table', {skip: !texlua && 'texlua not installed'}, () => {
  const bib = path.join(dir, 'refs.bib');
  const entries = B.parseBib(fs.readFileSync(bib, 'utf8'), bib).entries;
  const keys = ['a1','a2','a3','a4','a5','a6','a7','a8','p1','p2','b1','t1','m1','ghost','t2'];
  const aliases = {'J. Build. Eng.': 'Journal of Building Engineering', 'ISO': 'International Organization for Standardization'};
  const cases = [
    {keys, all: false, target: 'Building and Environment', aliases},
    {keys, all: false, target: 'Bldg. Environ.', aliases: {}},
    {keys: ['zz'], all: true, target: 'Nature', aliases: {}},
    {keys: ['a7', 'b1'], all: false, target: 'J Build Eng', aliases: {'j. build. eng': 'JBE'}},
  ];
  for (const c of cases) {
    const js = jsLines(V.summarise(entries, {keys: c.keys, all: c.all}, {target: c.target, aliases: c.aliases, currentYear: 2026}));
    const alias = Object.entries(c.aliases).map(([a, b]) => `${a}=>${b}`).join(';;');
    assert.deepEqual(lua(['summary', bib, c.keys.join(','), c.all ? '1' : '0', c.target, alias, '2026']), js);
  }
});

test('LaTeX reads cited keys and bibliographies from BibTeX and biblatex runs', {skip: !texlua && 'texlua not installed'}, t => {
  const tmp = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'venues-'));
  t.after(() => fs.rmSync(tmp, {recursive: true, force: true}));
  fs.writeFileSync(path.join(tmp, 'main.aux'), [
    '\\relax', '\\citation{a1,a2}', '\\citation{a2}', '\\citation{ a3 }', '\\bibstyle{plainnat}', '\\bibdata{refs,more.bib}', '\\@input{two.aux}',
    '\\abx@aux@cite{0}{b1}', '\\abx@aux@cite{b2}', '\\abx@aux@refcontext{nty}', '\\citation{*}'].join('\n'));
  fs.writeFileSync(path.join(tmp, 'main.bcf'), '<bcf:section number="0">\n<bcf:citekey order="1" intorder="1">c1</bcf:citekey>\n<bcf:citekey order="2" intorder="1">a1</bcf:citekey>\n</bcf:section>\n<bcf:datasource type="file" datatype="bibtex" glob="false">bl.bib</bcf:datasource>');
  const r = Object.fromEntries(lua(['aux', path.join(tmp, 'main.aux'), path.join(tmp, 'main.bcf')]).map(([k, ...v]) => [k, v.join('\t')]));
  assert.equal(r.input, 'two.aux');
  assert.equal(r.keys, 'a1,a2,a3,b1,b2,c1');
  assert.equal(r.bibs, 'refs.bib,more.bib,bl.bib');
  assert.equal(r.all, '1');
});
