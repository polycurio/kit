// Which Claude Code sessions are his chats and which are automated (spec §7.5 "Whose chats"): claude-mem's
// observers (most transcripts on this Mac), metis's own runs, and anything started in a temp folder.
import { join } from 'node:path';

export const automatedRoots = (home: string) => [join(home, '.claude-mem'), join(home, '.metis'), '/private/tmp', '/private/var/folders', '/tmp'];

export function isAutomated(cwd: string, home: string): boolean {
  return automatedRoots(home).some((dir) => cwd === dir || cwd.startsWith(dir + '/'));
}
