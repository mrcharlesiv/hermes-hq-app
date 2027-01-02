import assert from 'node:assert/strict'
import { chmod, mkdir, mkdtemp, realpath, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { localProfile, localProfileAsync } from '../electron/agent'
import { Profiles } from '../electron/profiles'
import { onThisComputer } from '../src/shared/computer'
import { setupCause, setupMessages } from '../src/shared/localSetup'

test('a setup problem is recognized on every computer, and other errors keep the plain retry', () => {
  for (const cause of ['install', 'profile', 'mismatch'] as const) {
    assert.equal(setupCause(setupMessages[cause]), cause)
    assert.equal(setupCause(onThisComputer(setupMessages[cause], 'win32')), cause)
  }
  for (const error of [undefined, '', 'Hermes timed out. Refresh before trying again.'])
    assert.equal(setupCause(error), undefined)
})

test('a missing install, a missing profile and a different folder are told apart', { skip: process.platform === 'win32' }, async () => {
  const { HERMES_HOME, HQ_BOT_HERMES } = process.env
  const root = await realpath(await mkdtemp(join(tmpdir(), 'hq-local-setup-')))
  const home = join(root, '.hermes')
  const ivy = join(home, 'profiles', 'ivy')
  const profiles = new Profiles(() => {
    throw new Error('No gateway in the unit suite')
  })
  const cause = async (name: string) => {
    const read = (error: unknown) => setupCause((error as Error).message)
    let now: string | undefined
    try {
      localProfile(profiles, name)
    } catch (error) {
      now = read(error)
    }
    const later = await localProfileAsync(profiles, name).then(() => undefined, read)
    assert.equal(later, now)
    return now
  }
  try {
    const scripts = join(home, 'hermes-agent/ui-tui/scripts')
    const bin = join(home, 'venv/bin')
    for (const folder of [scripts, bin, ivy]) await mkdir(folder, { recursive: true })
    await writeFile(join(scripts, 'gateway_bootstrap.py'), '')
    await writeFile(join(bin, 'python3'), '#!/bin/sh\n')
    await chmod(join(bin, 'python3'), 0o755)
    process.env.HERMES_HOME = home
    const add = (name: string, path: string) => profiles.rows.set(name, { name, path })
    add('ivy', ivy)
    assert.equal(await cause('ivy'), undefined)
    assert.equal(await cause('wren'), 'profile')
    assert.equal(await cause('../ivy'), 'profile')
    add('wren', join(home, 'profiles', 'wren'))
    assert.equal(await cause('wren'), 'profile')
    add('ivy', join(root, 'elsewhere'))
    assert.equal(await cause('ivy'), 'mismatch')
    await symlink(ivy, join(home, 'profiles', 'juno'))
    add('juno', join(home, 'profiles', 'juno'))
    assert.equal(await cause('juno'), 'mismatch')
    // A command line override without a home may point at another computer.
    delete process.env.HERMES_HOME
    process.env.HQ_BOT_HERMES = 'fictional-helper'
    assert.equal(await cause('ivy'), 'install')
  } finally {
    for (const [key, value] of Object.entries({ HERMES_HOME, HQ_BOT_HERMES }))
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    await rm(root, { recursive: true, force: true })
  }
})
