const ICONS = {
  book: 'M3 12.8V3.6C3 2.7 3.7 2 4.6 2H13v9.5H4.4c-.8 0-1.4.6-1.4 1.3S3.6 14 4.4 14H13M6 5h4',
  shield: 'M8 1.8l5 1.9v3.9c0 3.2-2.1 5.4-5 6.6-2.9-1.2-5-3.4-5-6.6V3.7zM5.7 8l1.6 1.6 3-3.2',
  pulse: 'M1.5 8.2h3l2-5.2 3 10 2-4.8h3',
  download: 'M8 2v8M4.8 7L8 10.2 11.2 7M2.5 13.5h11',
  compare: 'M4.5 13.5v-11M2 5l2.5-2.5L7 5M11.5 2.5v11M9 11l2.5 2.5L14 11',
  tag: 'M2.5 2.5h5.2l6 6-5.2 5.2-6-6zM5.3 5.3h.01',
  notes: 'M3.5 2h6l3 3v9h-9zM6 7.5h4M6 10.5h4',
};
function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg'), path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  for (const [key, value] of Object.entries({ viewBox: '0 0 16 16', class: 'icon', 'aria-hidden': true })) svg.setAttribute(key, value);
  path.setAttribute('d', ICONS[name]);
  svg.append(path);
  return svg;
}
{
  const PAGES = [
    ['api/', 'book', 'API reference', 'Public API of the latest stable release'],
    ['coverage/', 'shield', 'Test coverage', 'Unit test coverage of the develop branch'],
    ['ci/', 'pulse', 'CI/CD', 'How long checks, builds and releases take, what fails and which tests are flaky'],
    ['releases/', 'tag', 'Releases', 'What went into each release and how long a version is supported'],
  ];
  const script = document.currentScript, root = new URL('.', script.src).href, here = location.href;
  const element = (tag, properties, ...children) => {
    const node = Object.assign(document.createElement(tag), properties);
    node.append(...children);
    return node;
  };
  const isHome = !PAGES.some(([path]) => here.startsWith(root + path));
  if (isHome) {
    script.before(...PAGES.map(([path, image, title, about]) =>
      element('a', { className: 'card page', href: root + path, id: path.slice(0, -1) }, element('span', { className: 'badge-icon' }, icon(image)), element('strong', {}, title), about)));
  } else {
    const links = PAGES.map(([path, image, title]) => {
      const link = element('a', { href: root + path }, icon(image), title);
      if (here.startsWith(root + path)) link.setAttribute('aria-current', 'page');
      return link;
    });
    script.before(element('nav', { className: 'site' }, element('a', { href: root }, 'Mindbox iOS SDK'), ...links));
  }
}
document.addEventListener('click', ({ target }) => {
  const link = target.closest('a[href]');
  if (link && link.origin !== location.origin) Object.assign(link, { target: '_blank', rel: 'noopener' });
}, true);
