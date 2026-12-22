// Runs in the pages the user works on, before their own scripts: keeps the last errors, and
// describes the visible elements when Retouche captures the window.
//
// Never the text of the page: the capture shows it, unless the user hid it.
(() => {
  if (window.__retouche) return;

  const MAX_ERRORS = 20;
  const MAX_ELEMENTS = 4000;
  const errors = [];
  let mouse = null;

  const cut = (text, length) => (text.length > length ? `${text.slice(0, length - 1)}…` : text);

  function describe(value) {
    if (value instanceof Error) return `${value.name}: ${value.message}`;
    if (typeof value === "string") return value;
    try {
      return JSON.stringify(value) ?? String(value);
    } catch {
      return String(value);
    }
  }

  function note(message, source) {
    errors.push({ time: Date.now(), message: cut(message, 500), source: source || undefined });
    if (errors.length > MAX_ERRORS) errors.shift();
  }

  addEventListener("error", (event) => {
    if (event.message) note(event.message, event.filename && `${event.filename}:${event.lineno}:${event.colno}`);
    // An image or a script that did not load: the event has no message.
    else if (event.target?.tagName) note(`${event.target.tagName.toLowerCase()} failed to load`, event.target.src || event.target.href);
  }, true);
  addEventListener("unhandledrejection", (event) => note(`Unhandled rejection: ${describe(event.reason)}`));
  const consoleError = console.error;
  console.error = function (...values) {
    try {
      // React's messages are templates: fill them in.
      let [first, ...rest] = values;
      if (typeof first === "string") first = first.replace(/%[sdifoOc]/g, (mark) => {
        const value = rest.shift();
        return mark === "%c" || value === undefined ? "" : describe(value);
      });
      note([first, ...rest].map(describe).join(" "));
    } catch {
      // The page's own logging must go through, whatever happens here.
    }
    return consoleError.apply(this, values);
  };

  // The only way to know where the page starts in the window: a mouse event has both positions.
  const track = (event) => { mouse = { sx: event.screenX, sy: event.screenY, cx: event.clientX, cy: event.clientY }; };
  addEventListener("mousemove", track, { capture: true, passive: true });
  addEventListener("mousedown", track, { capture: true, passive: true });

  const isStable = (id) => id && !/^\d|[:.]|\d{4,}|^radix-|^headlessui-/.test(id);

  function selector(element) {
    const parts = [];
    for (let node = element; node?.nodeType === 1; node = node.parentElement ?? node.getRootNode()?.host) {
      const tag = node.localName;
      for (const name of ["data-testid", "data-test", "data-cy"]) {
        const value = node.getAttribute(name);
        if (value) return [`[${name}="${CSS.escape(value)}"]`, ...parts].join(" > ");
      }
      if (isStable(node.id)) return [`${tag}#${CSS.escape(node.id)}`, ...parts].join(" > ");
      if (tag === "body" || tag === "html") return [tag, ...parts].join(" > ");
      const twins = [...(node.parentElement?.children ?? [])].filter((other) => other.localName === tag);
      parts.unshift(twins.length > 1 ? `${tag}:nth-of-type(${twins.indexOf(node) + 1})` : tag);
      if (parts.length >= 6) break;
    }
    return parts.join(" > ");
  }

  // A path as the project knows it: without the server's address, its query or the root's folders.
  function sourcePath(path) {
    return path.replace(/^(webpack|file|https?):\/\/[^/]*/, "").replace(/^\/@fs/, "").replace(/\?[^:]*/, "").replace(/^\/\.?\//, "");
  }

  function react(element) {
    const key = Object.keys(element).find((name) => name.startsWith("__reactFiber$") || name.startsWith("__reactInternalInstance$"));
    if (!key) return null;
    const components = [];
    let source;
    for (let fiber = element[key]; fiber && components.length < 4; fiber = fiber.return) {
      const debug = fiber._debugSource;
      if (!source && debug?.fileName) source = `${debug.fileName}:${debug.lineNumber}`;
      if (!source && fiber._debugStack?.stack) {
        // React 19: the stack of the call that made the element, below React's own lines.
        const line = fiber._debugStack.stack.split("\n").slice(1).find((text) => /https?:|file:/.test(text) && !/node_modules|react[-_.]?(dom|jsx)|chunk-/.test(text));
        const found = line?.match(/((?:https?|file):[^\s()]+):(\d+):\d+/);
        if (found) source = `${sourcePath(found[1])}:${found[2]}`;
      }
      const type = fiber.type?.render ?? fiber.type?.type ?? fiber.type;
      const name = typeof type === "function" ? type.displayName || type.name : undefined;
      // Minified names say nothing.
      if (name && name.length > 2 && components.at(-1) !== name) components.push(name);
    }
    return { components, source };
  }

  function vue(element) {
    let instance = element.__vueParentComponent;
    if (!instance) return null;
    const components = [];
    let source;
    for (; instance && components.length < 4; instance = instance.parent) {
      const file = instance.type?.__file;
      source ??= file && sourcePath(file);
      const name = instance.type?.name || instance.type?.__name || file?.split("/").pop().replace(/\.vue$/, "");
      if (name) components.push(name);
    }
    return { components, source };
  }

  function origin(element) {
    const found = react(element) ?? vue(element) ?? {};
    const svelte = element.__svelte_meta?.loc;
    const astro = element.getAttribute("data-astro-source-file");
    if (svelte?.file) found.source ??= `${svelte.file}:${svelte.line + (svelte.line === 0 ? 1 : 0)}`;
    if (astro) found.source ??= `${astro}:${(element.getAttribute("data-astro-source-loc") ?? "").split(":")[0]}`;
    return { components: found.components?.length ? found.components : undefined, source: found.source };
  }

  function* walk(root) {
    for (const child of root.children) {
      yield child;
      yield* walk(child);
      if (child.shadowRoot) yield* walk(child.shadowRoot);
    }
  }

  function elements() {
    const list = [];
    for (const element of walk(document.body ?? document.documentElement)) {
      if (list.length >= MAX_ELEMENTS) break;
      const rect = element.getBoundingClientRect();
      if (rect.width < 2 || rect.height < 2 || rect.right < 0 || rect.bottom < 0 || rect.left > innerWidth || rect.top > innerHeight) continue;
      if (element.checkVisibility && !element.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
      list.push({
        x: rect.x, y: rect.y, width: rect.width, height: rect.height,
        element: { selector: selector(element), tag: element.localName, ...origin(element) },
      });
    }
    return list;
  }

  // The window in points, whatever the page's zoom, which every browser counts its own way.
  function geometry(zoom) {
    if (typeof mozInnerScreenX === "number") {
      // Firefox: the window's size and place are in the page's own pixels, and it tells where the page starts.
      return {
        outerWidth: outerWidth * zoom, outerHeight: outerHeight * zoom,
        offsetX: (mozInnerScreenX - screenX) * zoom, offsetY: (mozInnerScreenY - screenY) * zoom,
      };
    }
    return {
      outerWidth, outerHeight,
      offsetX: mouse ? mouse.sx - screenX - mouse.cx * zoom : undefined,
      offsetY: mouse ? mouse.sy - screenY - mouse.cy * zoom : undefined,
    };
  }

  Object.defineProperty(window, "__retouche", {
    value: Object.freeze({
      snapshot(zoom) {
        const now = Date.now();
        return {
          url: location.href,
          title: document.title,
          zoom, devicePixelRatio, innerWidth, innerHeight,
          ...geometry(zoom),
          elements: elements(),
          errors: errors.map(({ time, message, source }) => ({ at: (time - now) / 1000, message, source })),
        };
      },
    }),
  });
})();
