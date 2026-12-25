/** @type {import('tailwindcss').Config} */
export default {
  content: ['./index.html', './src/**/*.{ts,tsx}'],
  theme: {
    extend: {
      colors: {
        studio: {
          canvas: '#141413',
          surface: '#1B1B19',
          raised: '#262623',
          plot: '#10100F',
          rule: '#2C2C28',
          border: '#73706A',
          borderRaised: '#827E77',
        },
        ink: {
          primary: '#ECEAE4',
          secondary: '#B2AEA6',
          muted: '#9B978F',
        },
        accent: {
          amber: '#E29534',
          amberHover: '#EDA64B',
          steel: '#84AEC4',
        },
        signal: {
          clip: '#E86B61',
          clipBg: '#381917',
          clipInk: '#FAD6D2',
        },
      },
      fontFamily: {
        sans: [
          'SF Pro Display',
          'SF Pro Text',
          '-apple-system',
          'BlinkMacSystemFont',
          'Helvetica Neue',
          'sans-serif',
        ],
        mono: ['SF Mono', 'Menlo', 'Monaco', 'Consolas', 'ui-monospace', 'monospace'],
      },
    },
  },
  plugins: [],
};
