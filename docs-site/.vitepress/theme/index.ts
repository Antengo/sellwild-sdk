import DefaultTheme from 'vitepress/theme'
import ArchitectureDiagram from './components/ArchitectureDiagram.vue'
import PrivacyFlowDiagram from './components/PrivacyFlowDiagram.vue'
import './custom.css'

export default {
  extends: DefaultTheme,
  enhanceApp({ app }) {
    app.component('ArchitectureDiagram', ArchitectureDiagram)
    app.component('PrivacyFlowDiagram', PrivacyFlowDiagram)
  },
}
