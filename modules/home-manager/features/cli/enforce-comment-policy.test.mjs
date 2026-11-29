#!/usr/bin/env node
/**
 * Runs the comment-policy hook as Claude Code does, a payload on stdin, and checks its exit code:
 * 0 lets the edit through, 2 flags added comments. Usage: node enforce-comment-policy.test.mjs <hook>
 */
import { spawnSync } from 'node:child_process';
import process from 'node:process';

const hook = process.argv[2];
const project = '/work/project';
const file = `${project}/src/example.ts`;

function run(toolInput) {
  const r = spawnSync(process.execPath, [hook], {
    input: JSON.stringify({ tool_name: 'Edit', tool_input: { file_path: file, ...toolInput } }),
    env: { ...process.env, CLAUDE_PROJECT_DIR: project },
    encoding: 'utf8',
  });
  return { code: r.status, stderr: r.stderr };
}

const cases = [
  ['regex literal ending in an escaped slash', { old_string: '', new_string: 'const re = /^(?:a|b)\\//u;\n' }, 0],
  ['regex literal after return', { old_string: '', new_string: 'function f(s) {\n  return /x\\/\\//.test(s);\n}\n' }, 0],
  ['string with a URL', { old_string: '', new_string: "const url = 'https://example.com/a';\n" }, 0],
  ['double-quoted string with //', { old_string: '', new_string: 'const s = "a // b /* c */";\n' }, 0],
  ['template literal with //', { old_string: '', new_string: 'const t = `${host}//path /* x */ ${a}//b`;\n' }, 0],
  ['division', { old_string: '', new_string: 'const r = a / b / c;\nconst q = (x) / 2 / (y);\nlet z = 4; z /= 2;\n' }, 0],
  ['JSDoc', { old_string: '', new_string: '/**\n * Adds two numbers.\n */\nexport const add = (a, b) => a + b;\n' }, 0],
  ['eslint directive', { old_string: '', new_string: '// eslint-disable-next-line no-console\nconsole.log(1);\n' }, 0],
  ['comment already in the replaced text', { old_string: 'a(); // keep this\n', new_string: 'a(); // keep this\nb();\n' }, 0],
  ['added line comment', { old_string: '', new_string: 'const a = 1; // set a to one\n' }, 2],
  ['added block comment', { old_string: '', new_string: '/* block */\nconst b = 2;\n' }, 2],
  ['comment inside a template substitution', { old_string: '', new_string: 'const t = `${ a /* why */ }`;\n' }, 2],
  ['comment after a regex', { old_string: '', new_string: 'const re = /a\\//u; // matches a/\n' }, 2],
];

let failed = 0;
for (const [name, input, want] of cases) {
  const { code, stderr } = run(input);
  const ok = code === want;
  if (!ok) failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}: exit ${code}, want ${want}${ok ? '' : `\n${stderr}`}`);
}

const outside = spawnSync(process.execPath, [hook], {
  input: JSON.stringify({ tool_input: { file_path: '/tmp/scratch/x.ts', new_string: '// a comment\n' } }),
  env: { ...process.env, CLAUDE_PROJECT_DIR: project },
  encoding: 'utf8',
});
const scratchOk = outside.status === 0;
if (!scratchOk) failed++;
console.log(`${scratchOk ? 'ok  ' : 'FAIL'} file outside the project: exit ${outside.status}, want 0`);

console.log(failed ? `${failed} failed` : `all ${cases.length + 1} passed`);
process.exit(failed ? 1 : 0);
