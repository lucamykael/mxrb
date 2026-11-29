(async () => {
  const steps: string[] = [];
  const waitFor = async (predicate: () => boolean, label: string) => {
    const deadline = Date.now() + 10000;
    while (Date.now() < deadline) {
      if (predicate()) { steps.push(label); return; }
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    throw new Error("Timed out: " + label);
  };
  const input = (name: string) => document.querySelector<HTMLInputElement>(`.mx-name-${name} input`);
  const click = (name: string) => {
    const button = document.querySelector<HTMLButtonElement>(`.mx-name-${name}`);
    if (!button) throw new Error("Missing button: " + name);
    button.click();
  };
  await waitFor(() => !!document.querySelector(".mx-name-RunNotify"), "renamed widget");
  click("OpenFromSnippet");
  await waitFor(() => input("DraftInput")?.value === "Shared caption", "renamed parameter from snippet");
  const draft = input("DraftInput")!;
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!;
  setter.call(draft, "Changed via Ruby");
  draft.dispatchEvent(new Event("input", { bubbles: true }));
  draft.dispatchEvent(new Event("change", { bubbles: true }));
  draft.blur();
  // The native client commits the local variable on the next event turn.
  await new Promise((resolve) => setTimeout(resolve, 300));
  click("OpenChild");
  await waitFor(() => input("NestedDraft")?.value === "Changed via Ruby", "edited variable passed to child");
  click("CloseBoth");
  await waitFor(() => !input("DraftInput") && !input("NestedDraft"), "both popups closed");
  click("RunNotify");
  await waitFor(() => document.body.textContent!.includes("Background action completed"), "renamed microflow action");
  return { status: "passed", steps };
})();
