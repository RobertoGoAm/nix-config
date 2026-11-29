#!/usr/bin/env node
/**
 * PostToolUse gate for code comments. Flags comments an Edit/Write ADDS to a code file that fall
 * outside the allowed set — JSDoc (`/** ... *\/`), eslint/ts directives, tooling markers, or a
 * genuinely-obscure-code explanation. Exit 2 feeds the list back so they get removed. Fail-open:
 * any error exits 0 so real work is never blocked.
 *
 * In JavaScript and TypeScript, comments are found by tokenizing with the TypeScript scanner, so a
 * `//` or `/*` inside a string, a template literal or a regular expression is never read as one.
 * `typescript` comes from the hook's own node_modules, pinned by Nix, never from a project.
 */
import process from 'node:process';

let ts = null;
try {
  ts = (await import('typescript')).default;
} catch {
  ts = null;
}

const CODE = /\.(?:ts|tsx|mts|cts|js|jsx|mjs|cjs)$/;
const ALLOWED = [
  /eslint-disable/,
  /eslint-enable/,
  /@ts-(?:expect-error|ignore|nocheck)/,
  /sourceMappingURL/,
  /\bcovers:/,
  /\bCoverage:/,
  /biome-ignore/,
  /prettier-ignore/,
  /@ts-check/,
];

const K = ts?.SyntaxKind ?? {};

/** Tokens after which a `/` divides; anywhere else it starts a regular expression. */
const ENDS_EXPRESSION = new Set(!ts ? [] : [
  K.Identifier,
  K.PrivateIdentifier,
  K.NumericLiteral,
  K.BigIntLiteral,
  K.StringLiteral,
  K.NoSubstitutionTemplateLiteral,
  K.TemplateTail,
  K.RegularExpressionLiteral,
  K.CloseParenToken,
  K.CloseBracketToken,
  K.CloseBraceToken,
  K.ThisKeyword,
  K.SuperKeyword,
  K.TrueKeyword,
  K.FalseKeyword,
  K.NullKeyword,
  K.PlusPlusToken,
  K.MinusMinusToken,
]);

/** Every comment in JS/TS source, from the TypeScript scanner, with trivia kept. */
export function scanComments(text, file = 'x.ts') {
  const jsx = /\.[jt]sx$/.test(file);
  const scanner = ts.createScanner(ts.ScriptTarget.Latest, false, jsx ? ts.LanguageVariant.JSX : ts.LanguageVariant.Standard, text);
  const comments = [];
  const braces = [];
  let previous = K.Unknown;
  for (let token = scanner.scan(); token !== K.EndOfFileToken; token = scanner.scan()) {
    if (token === K.SingleLineCommentTrivia || token === K.MultiLineCommentTrivia) {
      comments.push(scanner.getTokenText());
      continue;
    }
    if (token === K.WhitespaceTrivia || token === K.NewLineTrivia) continue;
    if ((token === K.SlashToken || token === K.SlashEqualsToken) && !ENDS_EXPRESSION.has(previous)) {
      token = scanner.reScanSlashToken();
    } else if (token === K.TemplateHead) {
      braces.push('template');
    } else if (token === K.OpenBraceToken) {
      braces.push('brace');
    } else if (token === K.CloseBraceToken && braces.length) {
      if (braces.at(-1) === 'template') {
        token = scanner.reScanTemplateToken(false);
        if (token === K.TemplateTail) braces.pop();
      } else {
        braces.pop();
      }
    }
    previous = token;
  }
  return comments;
}

function stripStrings(line) {
  return line
    .replace(/'(?:[^'\\]|\\.)*'/g, "''")
    .replace(/"(?:[^"\\]|\\.)*"/g, '""')
    .replace(/`(?:[^`\\]|\\.)*`/g, '``');
}

/** Comments in other languages, line by line, skipping `//` and `/*` inside quoted strings. */
export function lineComments(text) {
  const comments = [];
  let block = null;
  for (const rawLine of String(text).split('\n')) {
    if (block !== null) {
      block += `\n${rawLine}`;
      if (rawLine.includes('*/')) {
        comments.push(block);
        block = null;
      }
      continue;
    }
    const code = stripStrings(rawLine);
    const lineIdx = code.indexOf('//');
    const blockIdx = code.indexOf('/*');
    if (lineIdx >= 0 && (blockIdx < 0 || lineIdx < blockIdx)) comments.push(code.slice(lineIdx));
    else if (blockIdx >= 0) {
      const rest = code.slice(blockIdx);
      if (rest.includes('*/', 2)) comments.push(rest);
      else block = rest;
    }
  }
  return comments;
}

/** The added comments outside the allowed set, as their first line, trimmed. */
export function offendingComments(blob, file = 'x.ts') {
  const text = String(blob);
  const found = CODE.test(file) && ts ? scanComments(text, file) : lineComments(text);
  return found
    .filter((c) => !c.startsWith('/**'))
    .filter((c) => !ALLOWED.some((re) => re.test(c)))
    .map((c) => c.split('\n')[0].trim());
}

function main() {
  let raw = '';
  process.stdin.on('data', (c) => (raw += c));
  process.stdin.on('end', () => {
    try {
      const payload = JSON.parse(raw);
      const input = payload.tool_input ?? {};
      const file = input.file_path ?? '';
      if (!CODE.test(file)) process.exit(0);

      const project = process.env.CLAUDE_PROJECT_DIR;
      if (project && !file.startsWith(`${project.replace(/\/$/, '')}/`)) process.exit(0);

      const priorRaw =
        typeof input.old_string === 'string'
          ? input.old_string
          : Array.isArray(input.edits)
            ? input.edits.map((e) => e?.old_string ?? '').join('\n')
            : '';
      const prior = new Set(offendingComments(priorRaw, file));

      let added = '';
      if (typeof input.new_string === 'string') added = input.new_string;
      else if (Array.isArray(input.edits)) added = input.edits.map((e) => e?.new_string ?? '').join('\n');
      else if (typeof input.content === 'string') added = input.content;

      const offenders = offendingComments(added, file).filter((c) => !prior.has(c));
      if (offenders.length === 0) process.exit(0);

      process.stderr.write(
        `[comment-policy] ${offenders.length} added comment(s) in ${file} are outside the allowed set ` +
          `(JSDoc, eslint/ts directives, tooling markers, or a genuinely-obscure-code explanation):\n` +
          offenders.map((c) => `  ${c}`).join('\n') +
          `\nRemove redundant, restating, or change-narrating comments — keep the code minimal. ` +
          `Explain a change in the gate or in chat, never in a code comment.\n`,
      );
      process.exit(2);
    } catch {
      process.exit(0);
    }
  });
}

if (import.meta.url === `file://${process.argv[1]}` || process.argv[1]?.endsWith('enforce-comment-policy.mjs')) main();
