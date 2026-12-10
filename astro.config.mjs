import { defineConfig } from 'astro/config';

// Static site. Pages build to rooms.html, room-*.html and index.html (not rooms/index.html) so every existing link keeps working,
// and the HTML is written out without whitespace compression so the pages render exactly as before.
export default defineConfig({
  output: 'static', // no server here: booking and Stripe code run as Supabase Edge Functions
  build: { format: 'file' },
  trailingSlash: 'never',
  compressHTML: false,
});
