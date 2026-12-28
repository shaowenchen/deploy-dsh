#!/usr/bin/env node
// Pick the newest published @deepseek-ai/dsh version from npm dist-tags
// (including prerelease tags such as `next`). Used by the scheduled release
// watcher to bump Dockerfile's DSH_VERSION without guessing from `latest` alone.
const url = 'https://registry.npmjs.org/@deepseek-ai/dsh'

function parse(version) {
  const [core, ...rest] = version.replace(/^v/, '').split('-')
  const nums = core.split('.').map(part => Number.parseInt(part, 10) || 0)
  while (nums.length < 3) nums.push(0)
  const prerelease = rest.length > 0 ? rest.join('-').split('.') : []
  return { nums, prerelease }
}

function compare(a, b) {
  const pa = parse(a)
  const pb = parse(b)
  for (let i = 0; i < 3; i++) {
    if (pa.nums[i] !== pb.nums[i]) return pa.nums[i] - pb.nums[i]
  }
  if (pa.prerelease.length === 0 && pb.prerelease.length === 0) return 0
  if (pa.prerelease.length === 0) return 1
  if (pb.prerelease.length === 0) return -1
  const length = Math.max(pa.prerelease.length, pb.prerelease.length)
  for (let i = 0; i < length; i++) {
    if (pa.prerelease[i] === undefined) return -1
    if (pb.prerelease[i] === undefined) return 1
    const na = /^\d+$/.test(pa.prerelease[i]) ? Number(pa.prerelease[i]) : pa.prerelease[i]
    const nb = /^\d+$/.test(pb.prerelease[i]) ? Number(pb.prerelease[i]) : pb.prerelease[i]
    if (na === nb) continue
    if (typeof na === 'number' && typeof nb === 'number') return na - nb
    if (typeof na === 'number') return -1
    if (typeof nb === 'number') return 1
    return String(na).localeCompare(String(nb))
  }
  return 0
}

const response = await fetch(url, { headers: { accept: 'application/json' } })
if (!response.ok) throw new Error('npm registry returned HTTP ' + response.status)
const document = await response.json()
const tags = document['dist-tags'] || {}
const candidates = [...new Set(Object.values(tags).filter(value => typeof value === 'string' && value))]
if (candidates.length === 0) throw new Error('no dist-tags found for @deepseek-ai/dsh')
candidates.sort(compare)
console.log(candidates[candidates.length - 1])
