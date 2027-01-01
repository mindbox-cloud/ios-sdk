const SITE = document.currentScript.src.replace(/[^/]*$/, ''), VERSION = new URL(document.currentScript.src).search;
const SHOWN_ERRORS = 3;
const GITHUB_KEEPS_DAYS = 7;
let names, history = [];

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

const nameOf = key => key === names.unitTests ? 'Unit tests' : key.split(' / ').at(-1);

function testCell(name, runs) {
  const job = runs.findLast(job => job.places?.[name]);
  return { code: name, source: job && `${REPOSITORY}/blob/${job.sha}/${job.places[name]}` };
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
  history = structuredClone(saved.jobs);
  history.forEach(applyNames);
  return saved;
}
