import { createFileRoute } from "@tanstack/react-router";
import { PuppetStudioApp } from "@/components/PuppetStudioApp";

export const Route = createFileRoute("/")({
  component: Index,
  head: () => ({
    meta: [
      { title: "2D Puppet Studio" },
      {
        name: "description",
        content:
          "2D Puppet Studio — Real-time 2D character rigging, animation timeline, body/hand/face tracking, NDI and OSC.",
      },
    ],
  }),
});

function Index() {
  return <PuppetStudioApp />;
}
