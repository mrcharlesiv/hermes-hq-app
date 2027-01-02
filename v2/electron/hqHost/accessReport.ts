import type { HostTool, RunGuard } from './types'

/** Capabilities belong to the current driver and reply. A sandbox error for one tool says nothing about another. */
export function accessReport(tools: HostTool[], guard: RunGuard, app: boolean, folderOnly = false) {
  const has = (name: string) => tools.some(tool => tool.name === name && (!app || tool.group === 'hq'))
  const commands = !folderOnly && (app || has('run_command'))
  const parameters = tools.find(tool => tool.name === 'run_command')?.inputSchema.properties
  const askOutside = !app && parameters && typeof parameters === 'object' && 'outside_limits' in parameters
  const describe = () => {
    const full = guard.access === 'full'
    return [
      'Access on the computer running HQ (including when chatting from a phone): ' + guard.access + (full && guard.autoApprove ? ', auto-approval on.' : ', auto-approval off.'),
      has('fetch_page') && ('Public web: fetch_page reads public HTTPS pages' +
        (guard.access === 'ask' || (!full && guard.apps?.()) ? ' with approval.' : '.')),
      has('read_local_page') && ('Local network, VPN and localhost: read_local_page can read one local HTTP(S) page as text. Ask for the exact URL if missing. ' +
        (full && guard.autoApprove ? 'Only a URL in the person’s current message qualifies for auto-approval.' : 'Use the tool to request approval for that address.') +
        ' No sign-ins or redirects.'),
      commands && (full ? 'Commands can use this computer’s network, subject to OS permissions.' :
        'Commands that need the network can request approval' + (askOutside ? ' with run_command, outside_limits=true and a reason.' : '.')),
      folderOnly && 'This dedicated host has no shell or local page reader.',
      has('browser_control') && 'Signed-in browsing needs one-time approval through browser_control.',
      has('computer_control') && 'Computer control needs one-time approval through computer_control.',
      'These are available tools. Reachability depends on this computer’s connection and permissions. Confirm a specific service only after it responds.',
    ].filter(Boolean).join('\n')
  }
  const tool: HostTool = {
    name: 'check_access', group: 'hq',
    description: 'Check current HQ network, app, file and command access and list available tools without contacting any device or website.',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    async run(_, call) {
      call.signal.throwIfAborted()
      const names = tools.filter(tool => !app || tool.group === 'hq').map(tool => tool.name)
      return { text: [
        describe(),
        !app && has('read_file') && (folderOnly ? 'Files are confined to this Bot’s folder.' :
          guard.access === 'full' ? 'Full file access within OS and HQ protections.' :
          'Can read files in the Bot’s folder and request permission for other files.'),
        has('find_app_tools') && 'Use find_app_tools for connected app actions. Check the requested action before claiming account access.',
        has('find_mcp_tools') && 'Use find_mcp_tools to check available MCP integrations.',
        names.length > 0 && 'HQ tools for this reply (permissions still apply): ' + names.join(', '),
      ].filter(Boolean).join('\n') }
    },
  }
  return {
    tool,
    instructions: () => '# Access in this reply\n' + describe() +
      '\nWhen asked what you can access, use check_access. Answer for this HQ Bot. Do not infer that all network access is blocked from one sandboxed command. Use the appropriate tool for a requested check. Never guess devices or probe the network.',
  }
}
