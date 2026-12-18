'use strict'
// #1001: the box codes `id:expected:-:-:old` that the result line of `scripts/ready-replay.sh --hollow-only` carries, the shape `replayBoxLines` of
// workflows/deliver-pipeline.js reads. `unjudged`: the change boxes a sandbox could not judge (old `-`); `hollow-codes`: the boxes red with the
// refusal `replay-hollow`, whose old code is their expected one. `items` are the command items of the list, `results` the file of `proof-replay.cjs run`.
function hollowCodes(kind, items, results) {
  const hollow = (item) => (results.red ?? []).includes(item.id) && results.boxes?.[item.id]?.old === item.expectedExit
  const chosen = items.filter(kind === 'unjudged' ? (item) => (results.unjudged ?? []).includes(item.id) : hollow)
  return chosen.map((item) => `${item.id}:${item.expectedExit}:-:-:${kind === 'unjudged' ? '-' : item.expectedExit}`).join(',')
}

module.exports = { hollowCodes }
