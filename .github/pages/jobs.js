const SITE = document.currentScript.src.replace(/[^/]*$/, ''), VERSION = new URL(document.currentScript.src).search;
const SHOWN_ERRORS = 3;
const GITHUB_KEEPS_DAYS = 7;
const QUIET_TEST_DAYS = 30;
const CLEAN_RUNS = { least: 30, usual: 150, most: 300 };
const OWN_RUNS = 3;
const SHIFT = { least: 5, share: .12, seconds: 20, explained: .15 };
let names, history = [], flakyFixes = [], goneTests = [];

const clock = seconds => seconds == null ? '–' : `${Math.floor(Math.round(seconds) / 60)}:${String(Math.round(seconds) % 60).padStart(2, '0')}`;
const hourAndMinute = value => new Date(value).toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Moscow' });
const moment = value => new Date(value).toLocaleString('en-GB', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Moscow' });
const median = values => {
  const sorted = [...values].sort((a, b) => a - b), size = sorted.length;
  return size ? (sorted[(size - 1) >> 1] + sorted[size >> 1]) / 2 : null;
};
const passed = job => job.result === 'success';

const jobLink = job => {
  if (time(job.started) > Date.now() - GITHUB_KEEPS_DAYS * DAY) return `${REPOSITORY}/actions/runs/${job.run}/job/${job.job}`;
  return job.pr ? pullLink(job.pr) : `${REPOSITORY}/commit/${job.sha}`;
};
const runLink = job => link(jobLink(job), day(job.started), time(job.started));

const passedOnRetry = job => history.some(other => other.run === job.run && other.key === job.key && other.attempt > job.attempt && passed(other));

function currentKey(workflow, name) {
  const { workflows, jobs } = names.renamed, key = `${workflows[workflow] || workflow} / ${name}`;
  return jobs[key] || key;
}

function currentStep(name) {
  const [, post, plain] = name.match(/^(Post )?(.*?)(?:@[0-9a-f]{40})?$/);
  return `${post || ''}${names.renamed.steps[plain] || plain}`;
}

function applyNames(job) {
  job.key = currentKey(job.workflow, job.name);
  job.steps = (job.steps || []).map(([name, seconds]) => [`${currentStep(name)}${name === job.whole_step ? ', with the build' : ''}`, seconds]);
  if (job.failed_step) job.failed_step = currentStep(job.failed_step);
}

const workflowOf = key => key.split(' / ')[0];
const isUpkeep = key => names.upkeep.includes(workflowOf(key)) || names.upkeep.includes(key);
const nameOf = key => key === names.unitTests ? 'Unit tests' : key.split(' / ').at(-1);

function testCell(name, runs) {
  const job = runs.findLast(job => job.places?.[name]);
  return { code: name, source: job && `${REPOSITORY}/blob/${job.sha}/${job.places[name]}` };
}

// A release is published from its own branch, or by hand from the branch it was merged to.
function jobsOfRelease({ version, merged, published, base }) {
  const isByHand = job => (base ? job.branch === base : /^(master|support\/.+)$/.test(job.branch)) && names.publishing.includes(workflowOf(job.key)) && (job.release || version) === version && time(job.started) >= time(merged) && time(job.started) <= time(published);
  const byHand = new Set(history.filter(isByHand).map(job => job.run));
  return history.filter(job => job.branch === `release/${version}` || byHand.has(job.run));
}

const failureErrors = job => {
  const tests = [...job.failed_tests || [], ...job.crashed_tests || []], all = tests.length ? tests : job.errors || [];
  const found = all.slice(0, SHOWN_ERRORS).map(error => tests.length ? testCell(error, [job]) : { code: error });
  if (all.length > SHOWN_ERRORS) found.push(`and ${all.length - SHOWN_ERRORS} more`);
  if (job.log) found.push({ log: [...(job.errors || []), '', ...job.log].join('\n').trim() });
  return found.length ? found : '–';
};

async function loadJobs() {
  const [loadedNames, saved] = await Promise.all([load(`${SITE}ci/names.json${VERSION}`), load(`${DATA}history.json`)]);
  names = loadedNames;
  ({ flakyFixes = [], goneTests = [] } = saved);
  history = structuredClone(saved.jobs);
  history.forEach(applyNames);
  for (const job of history) job.title &&= shortTitle(job.title);
  return saved;
}

const testKey = name => name.replace(/\(.*\)$/, '').replace(' ', '.');
const covers = (entry, test) => entry === test || entry === test.split('.')[0];
const includesTest = (names = [], test) => names.some(name => testKey(name) === test);
const passedWhenRepeated = (job, test) => passedOnRetry(job) || includesTest(job.passed_when_repeated, test);
const hasFix = (job, fix) => time(job.develop) >= time(fix.develop);

function flakyReason(failures, test) {
  const again = failures.filter(job => passedWhenRepeated(job, test)).length;
  if (again) return ['outdated', 'Flaky', again > 1 ? `passed when repeated ${again} times` : 'passed when repeated'];
  if (failures.some(job => job.branch === 'develop')) return ['unsupported', 'Maybe flaky', 'failed on develop'];
  const pulls = new Set(failures.filter(job => job.develop).map(job => job.pr)).size;
  return pulls > 1 ? ['unsupported', 'Maybe flaky', `failed in ${pulls} pull requests`] : null;
}

function flakyState(test, failures, runs, fix) {
  const recent = failures.filter(job => fix ? hasFix(job, fix) : passedWhenRepeated(job, test) || !includesTest(job.failed_when_repeated, test)), reason = flakyReason(recent, test);
  if (fix && reason) return ['outdated', `🔁 Came back after #${fix.pr}`, reason[2]];
  if (!fix && !reason) return null;
  const since = time(fix ? fix.develop : failures.at(-1).started), isBefore = job => time(job.started) <= since;
  const clean = runs.filter(job => passed(job) && (fix ? hasFix(job, fix) : job.develop && !isBefore(job))).length;
  const before = runs.filter(isBefore).length, failed = failures.filter(isBefore).length;
  const needed = failed ? Math.min(CLEAN_RUNS.most, Math.max(CLEAN_RUNS.least, Math.ceil(3 * before / failed))) : CLEAN_RUNS.usual;
  const isQuiet = Date.now() - since > QUIET_TEST_DAYS * DAY && clean >= needed, runsSince = `${number(clean)} clean runs of ${needed}`;
  if (fix) return isQuiet ? ['supported', 'Fixed', `${number(clean)} clean runs since`] : ['unsupported', 'Fixed, watching', runsSince];
  return isQuiet ? ['supported', 'Has not failed lately', `${number(clean)} clean runs since`] : [...reason.slice(0, 2), `${reason[2]}, ${runsSince}`];
}

function flakyTests() {
  const runs = history.filter(job => job.key === names.unitTests && (passed(job) || job.failed_tests)), tests = {};
  for (const job of runs) for (const name of job.failed_tests || []) (tests[testKey(name)] ??= { name, failures: [] }).failures.push(job);
  for (const entry of flakyFixes.flatMap(fix => fix.tests)) if (!Object.keys(tests).some(test => covers(entry, test))) tests[entry] = { name: entry, failures: [] };
  return Object.entries(tests).flatMap(([test, { name, failures }]) => {
    const fixes = flakyFixes.filter(fix => fix.tests.some(entry => covers(entry, test))).reverse();
    const state = flakyState(test, failures, runs, fixes.filter(fix => fix.develop).sort((a, b) => time(b.develop) - time(a.develop))[0]) || (fixes.length && ['unsupported', 'Fix is not in develop yet', '']);
    return state ? [{ name, failures, fixes, state: goneTests.includes(name) ? ['gone', 'No longer in the code', ''] : state }] : [];
  });
}

const middleOf = runs => median(runs.map(run => run.seconds));

// Grows each stretch run by run: sorting every pair of stretches anew takes seconds on the runs of a year.
function measureStretches(values, starts) {
  return new Map(starts.map(start => {
    const size = values.length + 1, middles = new Float64Array(size), spreads = new Float64Array(size), sorted = [];
    let total = 0, lower = 0;
    for (let end = start + 1; end < size; end++) {
      const value = values[end - 1], wasHalf = sorted.length >> 1;
      let from = 0, to = sorted.length;
      while (from < to) { const at = (from + to) >> 1; if (sorted[at] < value) from = at + 1; else to = at; }
      sorted.splice(from, 0, value);
      total += value;
      if (from < wasHalf) lower += value - sorted[wasHalf];
      const half = sorted.length >> 1, isOdd = sorted.length % 2;
      if (half > wasHalf) lower += sorted[half - 1];
      middles[end] = isOdd ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2;
      spreads[end] = total - 2 * lower - (isOdd ? sorted[half] : 0);
    }
    return [start, { middles, spreads }];
  }));
}

function findCuts(runs, rule) {
  const edges = runs.flatMap((run, index) => index && run.group !== runs[index - 1].group ? [index] : []);
  const stretches = measureStretches(runs.map(run => run.seconds), [0, ...edges]);
  const isShift = (before, after) => { const change = Math.abs(after - before); return change >= rule.seconds && change >= rule.share * before; };
  const search = (start, end) => {
    const inside = edges.filter(edge => edge >= start + rule.least && edge <= end - rule.least);
    const best = ways => {
      let found, least = stretches.get(start).spreads[end] * (1 - rule.explained);
      for (const cuts of ways) {
        const ends = [...cuts, end], parts = [start, ...cuts].map(from => stretches.get(from)), left = parts.reduce((sum, { spreads }, index) => sum + spreads[ends[index]], 0);
        if (left < least && cuts.every((cut, index) => isShift(parts[index].middles[cut], parts[index + 1].middles[ends[index + 1]]))) [found, least] = [cuts, left];
      }
      return found;
    };
    // After a change that was later taken back the time is the same on both ends, so no single cut explains it.
    const cuts = best(inside.map(edge => [edge])) || best(inside.flatMap(from => inside.filter(to => to >= from + rule.least).map(to => [from, to])));
    return cuts ? [start, ...cuts].flatMap((from, index) => [...(index ? [from] : []), ...search(from, cuts[index] ?? end)]) : [];
  };
  return search(0, runs.length);
}

function findShifts(runs, rule) {
  const cuts = findCuts(runs, rule), edges = [0, ...cuts, runs.length];
  return cuts.map((cut, index) => {
    const before = runs.slice(edges[index], cut), after = runs.slice(cut, edges[index + 2]), { group } = runs[cut];
    return { job: after.find(run => run.group === group && run.job.branch === 'develop').job, before, after };
  });
}

// The runs of a pull request already have its change, so next to the run on develop they show which one moved the time.
function timeShifts(key) {
  const runs = history.filter(job => job.key === key && passed(job)), ofPulls = Map.groupBy(runs.filter(job => job.event === 'pull_request'), job => job.pr), added = new Set();
  return findShifts(runs.filter(job => job.branch === 'develop').flatMap(job => {
    const group = job.pr || job.job, own = added.has(group) ? [] : (ofPulls.get(job.pr) || []).filter(other => time(other.started) < time(job.started)).slice(-OWN_RUNS);
    added.add(group);
    return [...own, job].map(run => ({ job: run, group, seconds: run.seconds }));
  }), SHIFT);
}
