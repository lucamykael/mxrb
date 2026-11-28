(async () => {
  const steps: string[] = [];
  const waitFor = async (predicate: () => boolean, label: string) => {
    const deadline = Date.now() + 10000;
    while (Date.now() < deadline) {
      if (predicate()) { steps.push(label); return; }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error('Timed out: ' + label);
  };
  await waitFor(() => document.body.textContent!.includes('Edited business home'), 'edited navigation');
  for (const [path, expected] of [['persist', 'accepted-edited|65'], ['remote', 'edited=payload']]) {
    const response = await fetch('/rest/audit/v1/audit/' + path);
    const actual = await response.text();
    if (!response.ok || actual !== expected) throw new Error(path + ': ' + response.status + ' ' + actual);
    steps.push(path + ': ' + actual);
  }
  document.querySelector<HTMLButtonElement>('.mx-name-RunClient')!.click();
  await waitFor(() => document.body.textContent!.includes('Edited client message'), 'edited nanoflow');
  return { status: 'passed', steps };
})();
