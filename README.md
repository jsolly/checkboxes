# Checkboxes.xyz

> [!NOTE]
> **Archived:** This repository is a read-only public archive and is no longer actively maintained or accepting pull requests. The live site remains up at [www.checkboxes.xyz](https://www.checkboxes.xyz).

A collection of checkbox implementations using different frameworks and approaches.

## Features

- Multiple implementation examples:
  - Datastar
  - React
  - Vue.js
  - Svelte
  - Alpine.js
  - Vanilla JavaScript
  - Hyperscript
  - CSS Only
  - jQuery
  - Stimulus
- Syntax highlighted collapsible code snippets
- Performance metrics for each implementation

## Development

```shell
bash scripts/setup-agent-environment.sh  # pinned tools, hooks, npm ci
npm run dev
```

Setup prints one `export PATH=…` line that puts mise's shims, and so the pinned
Node, uv and scanners, on PATH. Run it in each new shell (or activate mise in
your shell profile) before `npm run dev` or the gate. See
[development and release](docs/development.md#pinned-tools).

## Generate performance metrics

```shell
# Run these commands in sequence:
npm run build           # Build the project
npm run generate-stats  # Generate performance metrics from dist/
```

Bundle sizes and Code Complexity are always measured. Vibe Complexity requires a Gemini API key. Without one, existing Vibe Complexity scores are preserved. To refresh Vibe Complexity, create a `.env` file with your key:

```shell
# Get your key from https://aistudio.google.com/apikey
GEMINI_API_KEY=your_key_here
```

## Adding a New Framework Implementation (Forks)

This repository is archived and no longer accepts pull requests. If you fork the project, follow these steps to add another framework:

1. **Create Framework Files**
   - Create a new directory in `src/components` with your framework name
   - Add two required files:
     - `src/your-framework/your-framework<.tsx/jsx/etc>` - The checkbox implementation
     - `src/your-framework/your-framework-container.astro` - The display wrapper

2. **Add Framework Logo**
   - Add your framework's logo as an SVG file to `src/assets/logos/`
   - Name it consistently (e.g., `your-framework.svg`)
   - Example logo import in your container:

     ```astro
     ---
     import yourFrameworkLogo from "../../assets/logos/your-framework.svg";
     // ... other imports
     ---
     ```

3. **Update Framework Configuration**
   - Add the framework to `src/config/frameworks.ts`:

     ```typescript
     export const FRAMEWORKS = {
       yourFramework: {
         displayName: "Your Framework",  // Name shown in the UI
       },
       // ... existing frameworks
     };
     ```

4. **Add Framework Integration**
   - Install framework dependencies:

     ```bash
     npm install @astrojs/your-framework your-framework
     ```

   - Update `config/app/astro.ts` to add the framework integration:

     ```javascript
     import yourFramework from '@astrojs/your-framework';

     export default defineConfig({
       integrations: [
         // ... existing integrations
         yourFramework(),
       ],
     });
     ```

5. **Update Test Page**
   - Modify `src/pages/test/[framework].astro` to include your framework:

     ```astro
     ---
     import YourFramework from "../../components/your-framework/your-framework";
     // ... existing imports
     ---
     
     <div class="framework-container">
       {/* Add your framework */}
       {frameworkId === "yourFramework" && <YourFramework client:only="your-framework" />}
       {/* ... existing frameworks */}
     </div>
     ```

6. **Add Framework Stats**
   - Update `src/config/stats.ts` if your framework needs special handling:

     ```typescript
     SUPPORTED_EXTENSIONS: [
       ".tsx", 
       ".jsx", 
       ".astro", 
       ".vue", 
       ".svelte",
       ".your-extension"  // Add if needed
     ],
     ```

   - Generate framework stats:

     ```shell
     npm run generate-stats
     ```

At this point, your fork has the new framework wired in. For full framework integration, see the [Astro Framework Integration Guide](https://docs.astro.build/en/guides/integrations-guide/). This usually involves modifying the `config/app/astro.ts` file to add the framework and its configuration.

If you want to generate performance metrics for your new implementation, see the [Generate performance metrics](#generate-performance-metrics) section.

### Troubleshooting Setup

- If `generate-stats` fails, ensure:
  - Your GEMINI_API_KEY is valid and properly set in `.env` (only if refreshing Vibe Complexity)
  - You've run `npm run build` before running `npm run generate-stats`
  - Built test routes must not load implementation JavaScript from remote hosts (no jsDelivr/unpkg allowlist)
  - You ran setup's `export PATH=…` line, so the pinned Node is first on PATH
- For framework integration issues, check:
  - Required dependencies are installed
  - Framework is properly configured in config/app/astro.ts
  - TypeScript types are updated if needed
  - For stats generation issues, verify your implementation file matches the expected extension in `SUPPORTED_EXTENSIONS` within `src/config/stats.ts`

## Project Structure

```text
src/
├── components/
│   ├── react/
│   │   ├── ReactNestedCheckboxes.tsx
│   │   └── ReactContainer.astro
│   ├── alpine/
│   │   ├── alpine.astro
│   │   └── AlpineContainer.astro
│   ├── [other-frameworks]/     # Similar structure for other frameworks
│   │   └── ...
│   └── CodeBlock.astro         # Shared code display component
├── layouts/
│   └── Layout.astro            # Base layout
└── pages/
    └── index.astro            # Main page
```

## Future Enhancements

- [ ] Add more frameworks (Angular, Solid.js)
- [x] Add performance comparisons
- [ ] Create interactive playground
- [ ] Add more complex checkbox scenarios

## Notes on Performance Metrics

Each framework implementation is evaluated on three metrics:

### Bundle Size

- Measured in kibibytes (KiB)
- Calculated from built isolated `/test/{framework}` artifacts after `npm run build`
- Uses a separate build graph for demos, excluding shared gallery controls
- Includes first-party built chunks and inline JavaScript (no remote CDN runtimes)
- Represents normalized gzip-compressed implementation JavaScript above `/test/baseline`
- Lower scores are better

### Code Complexity

- Deterministic 0-100 composite of size, logic, reactive, nesting, and vocabulary
- Calculated from the actual implementation source shown on each card
- The `logic` axis reuses Decision Points (branch/template/selector counts)
- Higher scores indicate more implementation surface area

### Vibe Complexity

- AI-judged implementation complexity on a 0-100 scale
- Uses the same implementation source as Code Complexity
- Requires a Gemini API key to refresh
- Existing Vibe Complexity scores are preserved when no key is available

See [METHODOLOGY.md](METHODOLOGY.md) for counting rules, normalization, and reproduction steps.

The metrics are normalized using z-scores to provide relative performance indicators, displayed as colored badges:

- 🟢 Excellent (z-score < -1.5)
- 🟢 Good (z-score < -0.5)
- 🟡 Average (-0.5 ≤ z-score < 0.5)
- 🟠 Below Average (0.5 ≤ z-score < 1.5)
- 🔴 Poor (z-score ≥ 1.5)

## Production

The site is hosted as a static build on Vercel and remains live after archiving.

Live site: [www.checkboxes.xyz](https://www.checkboxes.xyz)

## Demo

Check out the live demo at [checkboxes.xyz](https://checkboxes.xyz)

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## Prerequisites

- Git, Bash >= 5 and Python >= 3.11, plus mise on non-Linux hosts; setup installs the pinned Node (`.mise.toml`)
- A Gemini API key (optional; only needed to refresh Vibe Complexity)
