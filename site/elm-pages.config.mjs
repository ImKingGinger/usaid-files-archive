import { defineConfig } from "vite";

// Static output only (dist/), served by GitHub Pages at the domain root.
// No adapter: every route is pre-rendered, nothing runs on a server.
export default {
  vite: defineConfig({}),
  headTagsTemplate(context) {
    // GA4 on every page. Elm reports each page view through the pageView port
    // (see index.ts), so gtag's automatic page_view is off.
    return `
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
<meta name="theme-color" content="#07090b" />
<script async src="https://www.googletagmanager.com/gtag/js?id=G-31612W4W8F"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());
  gtag('config', 'G-31612W4W8F', { send_page_view: false });
</script>
<link rel="icon" href="data:," />
<link rel="stylesheet" href="/style.css" />
`;
  },
  preloadTagForFile(file) {
    return !file.endsWith(".css");
  },
};
