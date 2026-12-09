// ESLint 8 config. `expo` brings the React, React Hooks and import rules.
module.exports = {
  root: true,
  extends: ['expo'],
  ignorePatterns: ['node_modules/', 'dist/', '.expo/', 'supabase/functions/'],
  rules: {
    // Path aliases (@store, @components, ...) are resolved by Babel, not by
    // eslint-plugin-import. `npm run build:check` bundles the app and fails
    // on any import that does not resolve.
    'import/no-unresolved': 'off',
    // eslint-plugin-import cannot parse React Native's Flow source.
    'import/namespace': 'off',
    'no-console': ['warn', { allow: ['warn', 'error'] }],
  },
  overrides: [
    {
      files: ['**/__tests__/**', '**/*.test.*', 'jest.setup.js'],
      env: { jest: true },
    },
  ],
};
