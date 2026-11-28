import { defineConfig } from 'vite';

// アプリのリソースはフラットにコピーされるので、index.html と JS / CSS だけの平らな構成で出力する。
// Shiki の言語の動的 import とハイライト用のワーカーも 1 つの JS に埋め込む。
export default defineConfig({
  base: './',
  build: {
    outDir: '../Siding/DiffViewDist',
    emptyOutDir: true,
    assetsDir: '',
    chunkSizeWarningLimit: 50_000,
    rollupOptions: {
      output: {
        inlineDynamicImports: true,
        entryFileNames: 'diffview.js',
        assetFileNames: 'diffview.[ext]',
      },
    },
  },
});
