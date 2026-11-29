interface EditedPlot extends HTMLElement {
  _fullData?: Array<{ name: string; x: unknown[]; y: unknown[] }>;
  _fullLayout?: { barmode: string; showlegend: boolean };
  emit(name: string, event: unknown): void;
}
(async () => {
  const names = ['ColumnChart', 'BarChart'];
  const plot = (name: string) => document.querySelector<EditedPlot>(`.mx-name-Stacked_${name} .js-plotly-plot`)!;
  const read = () => Object.fromEntries(names.map(name => [name, Object.fromEntries(
    (plot(name)?._fullData ?? []).map(trace => [trace.name,
      (name === 'BarChart' ? trace.y : trace.x).reduce<Record<string, number>>((total, label, index) => {
        const key = String(label);
        total[key] = (total[key] ?? 0) + Number((name === 'BarChart' ? trace.x : trace.y)[index]);
        return total;
      }, {})])
  )]));
  const wait = async (north: number, east: number) => {
    const deadline = Date.now() + 30000;
    while (Date.now() < deadline) {
      const data = read();
      if (names.every(name => data[name]['Edited North']?.A === north &&
        data[name]['Edited North']?.B === 8 && !data[name]['Edited South'] &&
        (east === 0 ? !data[name]['Edited East'] : data[name]['Edited East']?.C === east))) return data;
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    throw new Error('Edited chart mismatch: ' + JSON.stringify(read()));
  };
  const before = await wait(30, 0);
  for (const name of names) {
    if (plot(name)._fullLayout?.barmode !== 'group' || plot(name)._fullLayout?.showlegend !== false)
      throw new Error('Edited layout properties missing: ' + name);
  }
  plot('ColumnChart').emit('plotly_click', { points: [{ curveNumber: 0, pointIndex: 0 }] });
  const firstClick = await wait(37, 12);
  plot('BarChart').emit('plotly_click', { points: [{ curveNumber: 0, pointIndex: 0 }] });
  const secondClick = await wait(44, 24);
  return { status: 'passed', before, firstClick, secondClick };
})();
