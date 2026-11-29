// @ts-check
'use strict';

/**
 * Kinds of the paste options, as the dotted strings VS Code uses for
 * DocumentDropOrPasteEditKind: `authorship.mine` and `authorship.<author>`.
 *
 * VS Code asks a paste provider for a requested kind only when that kind contains one of
 * the kinds the provider declared (editor.action.pasteAs with a kind, #30). Declaring the
 * parent `authorship` is therefore not enough: every kind that can be returned is declared.
 */

const ROOT = 'authorship';
const MINE = ROOT + '.mine';

/** @param {string} key  author key such as "&AI: ChatGPT" */
function forAuthor(key) {
  const slug = key.replace(/[^A-Za-z0-9]+/g, '-').replace(/^-|-$/g, '').toLowerCase() || 'author';
  return ROOT + '.' + slug;
}

/** Every kind the provider can return for these authors, without duplicates, sorted. @param {string[]} keys */
function declared(keys) {
  return [...new Set([MINE, ...keys.map(forAuthor)])].sort();
}

/** VS Code's HierarchicalKind.contains: a kind contains itself and the kinds below it. @param {string} kind @param {string} other */
function contains(kind, other) {
  return kind === other || kind === '' || other.startsWith(kind + '.');
}

module.exports = { ROOT, MINE, forAuthor, declared, contains };
