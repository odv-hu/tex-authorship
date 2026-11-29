'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const P = require('../src/pastekinds');

const KEYS = ['&AI: ChatGPT', '*Reference', '@Anna Kovács'];

test('names the kinds after the owner and the authors', () => {
  assert.equal(P.MINE, 'authorship.mine');
  assert.equal(P.forAuthor('&AI: ChatGPT'), 'authorship.ai-chatgpt');
  assert.equal(P.forAuthor('*Reference'), 'authorship.reference');
  assert.equal(P.forAuthor('@Anna Kovács'), 'authorship.anna-kov-cs');
  assert.equal(P.forAuthor('@???'), 'authorship.author');
});

test('declares the owner and every author once', () => {
  assert.deepEqual(P.declared([...KEYS, '&AI: ChatGPT']),
    ['authorship.ai-chatgpt', 'authorship.anna-kov-cs', 'authorship.mine', 'authorship.reference']);
  assert.deepEqual(P.declared([]), ['authorship.mine']);
});

// VS Code keeps a provider for a requested kind only if the request contains a declared
// kind (providerMatchesPreference in copyPasteController.ts). See #30.
const keptFor = (requested, declared) => declared.some(kind => P.contains(requested, kind));

test('VS Code keeps the provider for every kind it can return', () => {
  const declared = P.declared(KEYS);
  for (const kind of [P.MINE, ...KEYS.map(P.forAuthor)]) assert.ok(keptFor(kind, declared), kind);
  assert.ok(keptFor(P.ROOT, declared), 'asking for any authorship option');
  assert.ok(!keptFor('authorship.someone-else', declared));
  assert.ok(!keptFor('text.plain', declared));
});

test('declaring only the parent kind loses the provider (#30)', () => {
  assert.ok(!keptFor('authorship.ai-chatgpt', [P.ROOT]));
});

/** Run the extension's own paste provider and registration against a recording vscode. */
function harness(authors) {
  class Kind {
    constructor(value) { this.value = value; }
    append(...parts) { return new Kind([this.value, ...parts].filter(Boolean).join('.')); }
  }
  class DocumentPasteEdit { constructor(insertText, title, kind) { Object.assign(this, { insertText, title, kind }); } }
  const document = text => {
    const lines = text.split('\n');
    return { languageId: 'latex', eol: 1, uri: { scheme: 'file', fsPath: '/paper/main.tex' }, lineCount: lines.length,
      getText: () => text, lineAt: i => ({ text: lines[i] }) };
  };
  const registrations = [], editors = [];
  const vscode = {
    EndOfLine: { CRLF: 2 }, DocumentPasteEdit,
    DocumentDropOrPasteEditKind: { Empty: new Kind(''), Text: new Kind('text') },
    workspace: { getConfiguration: () => ({ get: key => key === 'authors' ? authors : key === 'ownerName' ? 'Test Owner' : undefined }) },
    window: { get visibleTextEditors() { return editors; } },
    languages: { registerDocumentPasteEditProvider: (selector, provider, metadata) => {
      // Arrays from the vm context are copied so that deepEqual compares them with ours.
      const entry = { languages: Array.from(selector, s => s.language), kinds: Array.from(metadata.providedPasteEditKinds, kind => kind.value),
        mimeTypes: Array.from(metadata.pasteMimeTypes), disposed: false };
      registrations.push(entry);
      return { dispose: () => { entry.disposed = true; } };
    } },
  };
  const context = { module: { exports: {} }, console, Buffer, Error, setTimeout, clearTimeout,
    require: name => name === 'vscode' ? vscode : name === './references' ? {} : require(name.startsWith('.') ? path.resolve(__dirname, '../src', name) : name) };
  vm.runInNewContext(fs.readFileSync(path.resolve(__dirname, '../src/extension.js'), 'utf8')
    + '\nmodule.exports={pasteProvider,registerPasteProvider,disposePasteProvider};', context);
  const position = { line: 0, character: 0 };
  return { ...context.module.exports, registrations, document,
    show: text => { const doc = document(text); editors.splice(0, editors.length, { document: doc }); return doc; },
    active: () => registrations.filter(r => !r.disposed),
    returned: async doc => Array.from(await context.module.exports.pasteProvider.provideDocumentPasteEdits(doc, [{ start: position, end: position }],
      { get: () => ({ asString: async () => 'Pasted words.' }) }, {}, { isCancellationRequested: false }), edit => edit.kind.value) };
}

const AUTHORS = [{ label: 'AI: ChatGPT', kind: 'ai' }, { label: 'Reference', kind: 'reference' }];

test('the extension declares every kind its provider returns', async () => {
  const h = harness(AUTHORS);
  const doc = h.show('Before after.');
  h.registerPasteProvider();
  assert.equal(h.active().length, 1);
  const { kinds, mimeTypes, languages } = h.active()[0];
  assert.deepEqual(kinds, ['authorship.ai-chatgpt', 'authorship.mine', 'authorship.reference']);
  assert.deepEqual(mimeTypes, ['text/plain']);
  assert.deepEqual(languages, ['latex', 'tex']);
  const returned = await h.returned(doc);
  assert.deepEqual(returned, ['authorship.mine', 'authorship.ai-chatgpt', 'authorship.reference']);
  for (const kind of returned) assert.ok(keptFor(kind, kinds), kind);
});

test('the registration follows the authors of the visible documents', async () => {
  const h = harness(AUTHORS);
  h.show('Before after.');
  h.registerPasteProvider();
  h.registerPasteProvider();
  assert.equal(h.registrations.length, 1, 'unchanged authors do not register again');
  const doc = h.show('%[@Anna]\nHers.\n%[/@Anna]\nMine.');
  h.registerPasteProvider();
  assert.equal(h.registrations.length, 2);
  assert.equal(h.active().length, 1, 'the earlier registration is disposed');
  assert.ok(h.active()[0].kinds.includes('authorship.anna'));
  for (const kind of await h.returned(doc)) assert.ok(keptFor(kind, h.active()[0].kinds), kind);
  h.disposePasteProvider();
  assert.equal(h.active().length, 0);
});
