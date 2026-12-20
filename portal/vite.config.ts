import { defineConfig } from 'vite';

const pagePath = (file: string): string =>
  decodeURIComponent(new URL(`./${file}`, import.meta.url).pathname);

export default defineConfig({
  base: '/',
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    assetsDir: 'assets',
    sourcemap: false,
    rollupOptions: {
      input: {
        main: pagePath('index.html'),
        features: pagePath('features.html'),
        network: pagePath('network.html'),
        tailscale: pagePath('tailscale.html'),
        faq: pagePath('faq.html'),
      },
      output: {
        entryFileNames: 'assets/[name].[hash].js',
        chunkFileNames: 'assets/[name].[hash].js',
        assetFileNames: 'assets/[name].[hash][extname]',
      },
    },
  },
});
