module.exports = {
  extends: ['@commitlint/config-conventional'],
  rules: {
    'header-max-length': [2, 'always', 100],
    'subject-case': [2, 'always', 'lower-case'],

    // A body is prose, and the renderer wraps it. config-conventional caps body
    // and footer lines at 100 columns, which forces a hard wrap that has to be
    // redone by hand on every edit. The header keeps its limit: it is one line
    // either way.
    'body-max-line-length': [0, 'always', 100],
    'footer-max-line-length': [0, 'always', 100],
  },
};
