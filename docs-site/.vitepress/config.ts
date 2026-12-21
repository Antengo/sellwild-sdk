import { defineConfig } from 'vitepress'

export default defineConfig({
  title: 'Sellwild Docs',
  description: 'Add Sellwild ads and marketplace listings to your website or your iOS, Android or React Native app.',
  // DEPLOY.md is the maintainers' runbook; keep it in the repo, off the site.
  // The stub pages only point to where old content moved.
  srcExclude: ['DEPLOY.md'],
  // Links without .html. The CloudFront function in docs-site/infra/clean-urls.js maps
  // /guide/ios to guide/ios.html on S3; .html addresses keep working.
  cleanUrls: true,
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/favicon.svg' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.googleapis.com' }],
    ['link', { rel: 'preconnect', href: 'https://fonts.gstatic.com', crossorigin: '' }],
    ['link', { href: 'https://fonts.googleapis.com/css2?family=DM+Sans:ital,opsz,wght@0,9..40,100..1000;1,9..40,100..1000&family=IBM+Plex+Mono:wght@400;500;600&display=swap', rel: 'stylesheet' }],
  ],
  themeConfig: {
    logo: { light: '/logo.svg', dark: '/logo-dark.svg' },
    siteTitle: 'Docs',
    nav: [
      { text: 'Website', items: [
        { text: 'Add the web widget', link: '/web/' },
        { text: 'JavaScript reference', link: '/web/javascript' },
        { text: 'Web ad events', link: '/web/events' },
        { text: 'AMP pages', link: '/web/amp' },
        { text: 'Fully managed service', link: '/web/managed-service' },
        { text: 'Features you can ask for', link: '/web/requestable-features' },
      ]},
      { text: 'Apps', items: [
        { text: 'Overview', link: '/guide/' },
        { text: 'Quick start', link: '/guide/quick-start' },
        { text: 'iOS', link: '/guide/ios' },
        { text: 'Android', link: '/guide/android' },
        { text: 'React Native', link: '/guide/react-native' },
        { text: 'API reference', link: '/guide/api-reference' },
        { text: 'Changelog', link: '/guide/changelog' },
        { text: 'Features you can ask for', link: '/guide/requestable-features' },
      ]},
      { text: 'Contact us', link: 'mailto:info@antengo.com' },
    ],
    sidebar: {
      '/web/': [
        {
          text: 'Web widget',
          items: [
            { text: 'Add the web widget', link: '/web/' },
            { text: 'JavaScript reference', link: '/web/javascript' },
            { text: 'Web ad events', link: '/web/events' },
            { text: 'AMP pages', link: '/web/amp' },
          ],
        },
        {
          text: 'Working with Sellwild',
          items: [
            { text: 'Fully managed service', link: '/web/managed-service' },
            { text: 'Features you can ask for', link: '/web/requestable-features' },
          ],
        },
      ],
      '/guide/': [
        {
          text: 'Getting started',
          items: [
            { text: 'Overview', link: '/guide/' },
            { text: 'Before you start', link: '/guide/before-you-start' },
            { text: 'Quick start', link: '/guide/quick-start' },
          ],
        },
        {
          text: 'Platform guides',
          items: [
            { text: 'iOS (Swift)', link: '/guide/ios' },
            { text: 'Android (Kotlin)', link: '/guide/android' },
            { text: 'React Native', link: '/guide/react-native' },
          ],
        },
        {
          text: 'Ads',
          items: [
            { text: 'Ad events', link: '/guide/ad-events' },
            { text: 'Ad sizes and layout', link: '/guide/ad-sizes' },
          ],
        },
        {
          text: 'Privacy and identity',
          items: [
            { text: 'Privacy and consent', link: '/guide/privacy' },
            { text: 'Audience signals', link: '/guide/audience-signals' },
            { text: 'app-ads.txt', link: '/guide/app-ads-txt' },
          ],
        },
        {
          text: 'Reference',
          items: [
            { text: 'API reference', link: '/guide/api-reference' },
            { text: 'Troubleshooting', link: '/guide/troubleshooting' },
            { text: 'Changelog and upgrading', link: '/guide/changelog' },
            { text: 'Features you can ask for', link: '/guide/requestable-features' },
          ],
        },
      ],
    },
    socialLinks: [
      { icon: 'github', link: 'https://github.com/Antengo/sellwild-sdk' },
    ],
    footer: {
      message: 'Technical questions: <a href="mailto:sdk@sellwild.com">sdk@sellwild.com</a>. Everything else: <a href="mailto:info@antengo.com">info@antengo.com</a>',
      copyright: 'Copyright 2026 Sellwild, Inc. All rights reserved.',
    },
    search: {
      provider: 'local',
    },
  },
})
