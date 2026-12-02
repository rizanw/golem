// Monochrome code themes: commands in ink, comments and punctuation muted, on
// the `face-2` background so code blocks read as wells in the page. Keeping code
// colourless means the only colour a reader meets is a real warning.
const theme = (type, { bg, ink, mute }) => ({
  name: `golem-${type}`,
  type,
  colors: { 'editor.background': bg, 'editor.foreground': ink },
  tokenColors: [
    { settings: { foreground: ink } },
    { scope: ['comment', 'punctuation', 'punctuation.definition.comment'], settings: { foreground: mute, fontStyle: '' } },
  ],
});

export const golemDark = theme('dark', { bg: '#2a2b2f', ink: '#f2f2f0', mute: '#9b9da2' });
export const golemLight = theme('light', { bg: '#e8e9eb', ink: '#1b1c1e', mute: '#5c5e63' });
