import { defineConfig } from 'vite-plus';

// アプリのリソースはフラットにコピーされるので、index.html と JS / CSS だけの平らな構成で出力する。
// Shiki の言語の動的 import とハイライト用のワーカーも 1 つの JS に埋め込む。
export default defineConfig({
  fmt: { singleQuote: true, printWidth: 140 },
  test: { include: ['src/**/*.test.ts'] },
  lint: {
    jsPlugins: [{ name: 'vite-plus', specifier: 'vite-plus/oxlint-plugin' }],
    rules: { 'vite-plus/prefer-vite-plus-imports': 'error' },
    options: { typeAware: true, typeCheck: true },
  },
  base: './',
  build: {
    outDir: '../Siding/DiffViewDist',
    emptyOutDir: true,
    assetsDir: '',
    chunkSizeWarningLimit: 50_000,
    // バンドルに入れた npm パッケージのライセンス表記。アプリのリソースに入る
    license: { fileName: 'THIRD_PARTY_NOTICES-diffview.md' },
    rollupOptions: {
      output: {
        inlineDynamicImports: true,
        entryFileNames: 'diffview.js',
        assetFileNames: 'diffview.[ext]',
      },
    },
  },
});
