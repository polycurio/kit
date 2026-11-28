import { expect, test } from 'bun:test';
import { automatedRoots, isAutomated } from './automated';

const HOME = '/Users/h';

test('should treat claude-mem observers, metis runs and temp folders as automated', () => {
  for (const cwd of ['/Users/h/.claude-mem/observer-sessions', '/Users/h/.metis/run/courier', '/private/tmp/claude-501/x', '/private/var/folders/1t/T/tmp', '/tmp/a'])
    expect(isAutomated(cwd, HOME)).toBe(true);
});

test('should keep his chats in the umbrella folder and worktrees', () => {
  for (const cwd of ['/Users/h/work/main-repos', '/Users/h/work/wt-ui-copilot', '/Users/h/work/main-repos/metis', '/Users/h'])
    expect(isAutomated(cwd, HOME)).toBe(false);
});

test('should list the automated roots under the given home', () => {
  expect(automatedRoots(HOME)).toEqual(['/Users/h/.claude-mem', '/Users/h/.metis', '/private/tmp', '/private/var/folders', '/tmp']);
});
