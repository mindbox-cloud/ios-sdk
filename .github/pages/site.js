{
  const PAGES = [
    ['api/', 'API reference', 'Public API of the latest stable release'],
    ['coverage/', 'Test coverage', 'Unit test coverage of the develop branch'],
    ['ci/', 'CI and releases', 'How long the checks take, what fails and what went into each release'],
  ];
  const script = document.currentScript, root = new URL('.', script.src).href, here = location.href;
  const element = (tag, properties, ...children) => {
    const node = Object.assign(document.createElement(tag), properties);
    node.append(...children);
    return node;
  };
  const isHome = !PAGES.some(([path]) => here.startsWith(root + path));
  if (isHome) {
    script.before(...PAGES.map(([path, title, about]) =>
      element('a', { className: 'card page', href: root + path }, element('strong', {}, title), about)));
  } else {
    const links = PAGES.map(([path, title]) => {
      const link = element('a', { href: root + path }, title);
      if (here.startsWith(root + path)) link.setAttribute('aria-current', 'page');
      return link;
    });
    script.before(element('nav', { className: 'site' }, element('a', { href: root }, 'Mindbox iOS SDK'), ...links));
  }
}
