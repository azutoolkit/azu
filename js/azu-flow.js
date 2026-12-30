// The workflow canvas of the dev dashboard: Vue Flow with dagre's layout, as in JoobQUI. The dashboard's script loads it
// (`<path>/flow.js`) the first time a panel shows a `workflow`, and calls `AzuFlow.draw(box, steps)` again whenever the steps
// changed. A step is {id, name, about, status, state, notes: [[status, text]], needs: [ids]}. What a step says is only ever
// set as text. Colours are the dashboard's own (`ui/dashboard.css`), so it follows the theme.
import dagre from "@dagrejs/dagre";
import { Background } from "@vue-flow/background";
import flow from "@vue-flow/core/dist/style.css";
import { Controls } from "@vue-flow/controls";
import controls from "@vue-flow/controls/dist/style.css";
import { Handle, MarkerType, Position, VueFlow, useVueFlow } from "@vue-flow/core";
import { MiniMap } from "@vue-flow/minimap";
import minimap from "@vue-flow/minimap/dist/style.css";
import { createApp, h, nextTick, onMounted, shallowReactive, watch } from "vue";

const LABELS = { zoomin: "Zoom in", zoomout: "Zoom out", fitview: "Show every step" };
const READABLE = 0.75; // Below this zoom a step cannot be read: the canvas starts at the step that matters instead.

const canvases = new WeakMap(); // box -> its state

const StepNode = ({ data: { step } }) => h("div", { class: "azd-flow-node", "data-status": step.status, "data-running": step.state === "running" || undefined }, [
  h(Handle, { type: "target", position: Position.Left, connectable: false }),
  h("div", { class: "azd-flow-head" }, [
    h("strong", { class: "azd-mono" }, step.name),
    h("span", { class: `azd-badge is-${step.status}` }, [h("span", { class: "azd-dot", "aria-hidden": "true" }), step.state]),
  ]),
  step.about ? h("p", step.about) : null,
  ...step.notes.map(([status, note]) => h("span", { class: "azd-flow-note", "data-status": status }, note)),
  h(Handle, { type: "source", position: Position.Right, connectable: false }),
]);

const edgesOf = (steps) => {
  const byId = new Map(steps.map((step) => [step.id, step]));
  return steps.flatMap((step) => step.needs.filter((id) => byId.has(id)).map((id) => {
    const passed = byId.get(id).status === "good";
    const color = passed ? "var(--good)" : "var(--muted)";
    return {
      id: `${id}>${step.id}`, source: id, target: step.id, type: "smoothstep", animated: step.state === "running",
      markerEnd: { type: MarkerType.ArrowClosed, color }, style: { stroke: color, strokeWidth: passed ? 2 : 1.5 },
    };
  }));
};

// Left to right by dependency, from the sizes the boxes really have.
export function layout(steps, sizeOf) {
  const graph = new dagre.graphlib.Graph();
  graph.setGraph({ rankdir: "LR", nodesep: 28, ranksep: 64, marginx: 16, marginy: 16 });
  graph.setDefaultEdgeLabel(() => ({}));
  steps.forEach((step) => graph.setNode(step.id, { ...sizeOf(step.id) }));
  steps.forEach((step) => step.needs.filter((id) => graph.hasNode(id)).forEach((id) => graph.setEdge(id, step.id)));
  dagre.layout(graph);
  return new Map(steps.map(({ id }) => {
    const { x, y, width, height } = graph.node(id);
    return [id, { x: x - width / 2, y: y - height / 2 }];
  }));
}

// Where to look first: what failed, else what runs or comes next.
export const telling = (steps) => steps.find((step) => step.status === "bad") ?? steps.find((step) => step.status !== "good") ?? steps.at(-1);

const Canvas = {
  props: ["state", "box"],
  setup({ state, box }) {
    const canvas = useVueFlow({ id: box.id });
    const shape = () => state.steps.map((step) => `${step.id}<${step.needs}<${step.notes.length}`).join("|");
    let shown = "";

    async function arrange() {
      const places = layout(state.steps, (id) => canvas.findNode(id)?.dimensions ?? { width: 230, height: 110 });
      state.places = places;
      await nextTick();
      if (shown === shape()) return;
      shown = shape();
      await canvas.fitView({ padding: 0.12, maxZoom: 1 });
      if (canvas.viewport.value.zoom >= READABLE) return;
      const step = telling(state.steps);
      const { x, y } = places.get(step.id);
      const { width, height } = canvas.findNode(step.id).dimensions;
      await canvas.setCenter(x + width / 2, y + height / 2, { zoom: 0.9 });
    }

    canvas.onNodesInitialized(arrange);
    watch(() => state.steps, () => nextTick(arrange));
    onMounted(() => Object.entries(LABELS).forEach(([name, label]) => {
      const button = box.querySelector(`.vue-flow__controls-${name}`);
      button?.setAttribute("aria-label", label);
      button?.setAttribute("title", label);
    }));

    return () => h(VueFlow, {
      id: box.id,
      nodes: state.steps.map((step) => ({ id: step.id, type: "step", position: state.places.get(step.id) ?? { x: 0, y: 0 }, data: { step } })),
      edges: edgesOf(state.steps),
      nodesDraggable: false, nodesConnectable: false, elementsSelectable: false, nodesFocusable: false, edgesFocusable: false,
      minZoom: 0.25, maxZoom: 1.5, zoomOnScroll: false, preventScrolling: false, // the wheel scrolls the page; Ctrl or Cmd zooms
    }, {
      "node-step": StepNode,
      default: () => [
        h(Background, { gap: 20, patternColor: "var(--border-strong)" }),
        h(Controls, { position: "bottom-left", showInteractive: false }),
        state.steps.length > 8 && h(MiniMap, { // a small workflow fits the canvas: the map would only cover it
           position: "bottom-right", pannable: true, zoomable: true, maskColor: "color-mix(in srgb, var(--muted) 22%, transparent)", ariaLabel: "Map of the workflow", nodeColor: ({ data }) => `var(--${{ good: "good", warn: "warn", bad: "bad" }[data.step.status] ?? "faint"})` }),
      ],
    });
  },
};

function addStyles() {
  if (document.getElementById("azd-flow-css")) return;
  const style = Object.assign(document.createElement("style"), { id: "azd-flow-css", textContent: (flow + controls + minimap).replace(/box-shadow:[^;}]*/g, "") });
  document.head.prepend(style); // the dashboard's own rules win
}

export function draw(box, steps) {
  const known = canvases.get(box);
  if (known) {
    known.steps = steps;
    return;
  }
  addStyles();
  const state = shallowReactive({ steps, places: new Map() });
  canvases.set(box, state);
  createApp(Canvas, { state, box }).mount(box);
}

globalThis.AzuFlow = { draw, layout, telling };
