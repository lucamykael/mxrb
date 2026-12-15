# frozen_string_literal: true

require 'spec_helper'

# rubocop:disable Metrics/BlockLength
RSpec.describe 'The diagram of an edited flow' do
  def writer(version = '11.12.1') = Mxrb::Writer.new('/tmp/unused.mpr', version:, modules: [])

  def step(id, position, type: 'ActionActivity', size: '120;60', **fields)
    { '$ID' => id, '$Type' => "Microflows$#{type}", 'RelativeMiddlePoint' => position, 'Size' => size }
      .merge(fields.transform_keys(&:to_s))
  end

  def log(id, position, text, **fields)
    action = { '$Type' => 'Microflows$LogMessageAction', 'Level' => 'Info', 'Node' => "'App'", 'Text' => text }
    step(id, position, Action: action, Caption: "Caption of #{id}", **fields)
  end

  def line(from, to, value = nil, error: false, curve: { 'Line' => {} })
    { '$ID' => "#{from}-#{to}", '$Type' => 'Microflows$SequenceFlow', 'OriginPointer' => from,
      'DestinationPointer' => to, 'IsErrorHandler' => error,
      'CaseValues' => [2, { '$Type' => 'Microflows$EnumerationCase', 'Value' => value.to_s }] }.merge(curve)
  end

  def edit(stored, generated, version: '11.12.1')
    source, target = [stored, generated].map do |objects, flows|
      { 'ObjectCollection' => { 'Objects' => [3, *objects] }, 'Flows' => [3, *flows] }
    end
    writer(version).send(:preserve_flow_auxiliary_objects, target, source)
    [target['ObjectCollection']['Objects'].drop(1).to_h { [_1['$ID'], _1] }, target['Flows'].drop(1)]
  end

  def positions(objects) = objects.transform_values { _1['RelativeMiddlePoint'] }

  def start(id = 'start') = step(id, '0;100', type: 'StartEvent', size: '20;20')
  def finish(id, position) = step(id, position, type: 'EndEvent', size: '20;20', ReturnValue: '')

  let(:stored) do
    [[start, log('a', '150;100', 'first'), log('b', '310;100', 'second'), finish('end', '450;100')],
     [line('start', 'a'), line('a', 'b'), line('b', 'end')]]
  end

  it 'puts a new step after the one it follows and moves the rest to make room' do
    objects, flows = edit(
      stored,
      [[start('1'), log('2', '0;0', 'first'), log('3', '0;0', 'new'), log('4', '0;0', 'second'), finish('5', '0;0')],
       [line('1', '2'), line('2', '3'), line('3', '4'), line('4', '5')]]
    )

    expect(positions(objects)).to eq(
      'start' => '0;100', 'a' => '150;100', '3' => '310;100', 'b' => '470;100', 'end' => '610;100'
    )
    expect(objects.dig('b', 'Caption')).to eq('Caption of b')
    expect(flows.find { _1['OriginPointer'] == 'a' })
      .to include('OriginConnectionIndex' => 1, 'DestinationConnectionIndex' => 3)
  end

  it 'pairs the steps around a changed and a removed one' do
    objects, = edit(
      stored,
      [[start('1'), log('2', '0;0', 'changed'), finish('5', '0;0')], [line('1', '2'), line('2', '5')]]
    )

    expect(positions(objects)).to eq('start' => '0;100', 'a' => '150;100', 'end' => '450;100')
  end

  it 'keeps the caption of a step that changed place, and gives it a new place' do
    objects, = edit(
      stored,
      [[start('1'), log('2', '0;0', 'second'), log('3', '0;0', 'first'), finish('4', '0;0')],
       [line('1', '2'), line('2', '3'), line('3', '4')]]
    )

    expect(objects.keys).to contain_exactly('start', 'a', 'b', 'end')
    expect(objects.transform_values { _1['Caption'] }).to include('a' => 'Caption of a', 'b' => 'Caption of b')
    order = %w[start b a end].map { |id| objects[id]['RelativeMiddlePoint'].to_i }
    expect(order).to eq(order.sort.uniq)
  end

  it 'wraps a step in a decision, and leads the empty branch around it' do
    split = step('3', '0;0', type: 'ExclusiveSplit', size: '90;60', SplitCondition: { 'Expression' => 'true' })
    merge = step('5', '0;0', type: 'ExclusiveMerge', size: '40;40')
    steps = [start('1'), log('2', '0;0', 'first'), split, log('4', '0;0', 'second'), merge, finish('6', '0;0')]
    flows = [line('1', '2'), line('2', '3'), line('3', '4', true), line('3', '5', false),
             line('4', '5'), line('5', '6')]
    objects, lines = edit(stored, [steps, flows])

    expect(positions(objects)).to eq(
      'start' => '0;100', 'a' => '150;100', '3' => '295;100', 'b' => '440;100', '5' => '560;100', 'end' => '630;100'
    )
    expect(lines.find { _1['$ID'] == '3-5' }).to include(
      'OriginConnectionIndex' => 2, 'DestinationConnectionIndex' => 2,
      'Line' => { 'OriginControlVector' => '0;70', 'DestinationControlVector' => '0;70' }
    )
  end

  it 'puts a second branch below the first, and an error path below its step' do
    split = step('split', '150;100', type: 'ExclusiveSplit', size: '90;60')
    before = [[start, split, finish('end', '300;100')], [line('start', 'split'), line('split', 'end', true)]]
    objects, = edit(before, [
                      [start, split.dup, finish('end', '0;0'), log('new', '0;0', 'other'), finish('out', '0;0'),
                       finish('failed', '0;0')],
                      [line('start', 'split'), line('split', 'end', true), line('split', 'new', false),
                       line('new', 'out'), line('new', 'failed', error: true)]
                    ])

    expect(positions(objects)).to include('split' => '150;100', 'end' => '300;100', 'new' => '295;180',
                                          'out' => '405;180', 'failed' => '295;260')
  end

  it 'follows a diagram that runs down, left or up' do
    { '0;250' => ['0;180', [2, 0]], '-150;100' => ['-110;100', [3, 1]], '0;-50' => ['0;20', [0, 2]] }
      .each do |position, (expected, sides)|
        before = [[start, finish('end', position)], [line('start', 'end')]]
        after = [[start, log('new', '0;0', 'x'), finish('end', '0;0')], [line('start', 'new'), line('new', 'end')]]
        objects, flows = edit(before, after)

        expect(objects['new']['RelativeMiddlePoint']).to eq(expected)
        expect(flows.first.values_at('OriginConnectionIndex', 'DestinationConnectionIndex')).to eq(sides)
      end
  end

  it 'leads a line around a step in a column, in the fields of older versions' do
    split = step('split', '0;200', type: 'ExclusiveSplit', size: '90;60')
    merge = step('merge', '0;400', type: 'ExclusiveMerge', size: '40;40')
    old = { curve: {} }
    before = [[start, split, log('a', '0;300', 'first'), merge, finish('end', '0;500')],
              [line('start', 'split', **old), line('split', 'a', true, **old), line('a', 'merge', **old),
               line('merge', 'end', **old)]]
    added = line('split', 'merge', false, **old)
    _objects, flows = edit(before, [before.first.map(&:dup), [*before.last, added]], version: '9.6.1')

    expect(flows.find { _1['$ID'] == 'split-merge' }).to include(
      'OriginConnectionIndex' => 1, 'OriginBezierVector' => '100;0', 'DestinationBezierVector' => '100;0'
    )
  end

  it 'drops a new merge that joins nothing and keeps a stored one' do
    bend = step('bend', '230;100', type: 'ExclusiveMerge', size: '20;20')
    before = [[*stored.first, bend], [line('start', 'a'), line('a', 'bend'), line('bend', 'b'), line('b', 'end')]]
    merge = ->(id) { step(id, '0;0', type: 'ExclusiveMerge', size: '40;40') }
    objects, flows = edit(
      before,
      [[start('1'), log('2', '0;0', 'first'), merge.call('3'), log('4', '0;0', 'second'), merge.call('5'),
        finish('6', '0;0')],
       [line('1', '2'), line('2', '3'), line('3', '4'), line('4', '5'), line('5', '6')]]
    )

    expect(objects.keys).to contain_exactly('start', 'a', 'bend', 'b', 'end')
    expect(flows.map { _1.values_at('OriginPointer', 'DestinationPointer') })
      .to eq([%w[start a], %w[a bend], %w[bend b], %w[b end]])
  end

  it 'grows a loop with its steps and moves what stood beside it' do
    loop_step = lambda do |id, size, steps|
      step(id, '250;150', type: 'LoopedActivity', size:, ObjectCollection: { 'Objects' => [3, *steps] })
    end
    before = [[start, loop_step.call('loop', '200;120', [log('in', '100;60', 'inside')]), finish('end', '400;150')],
              [line('start', 'loop'), line('loop', 'end')]]
    after = [[start('1'), loop_step.call('2', '300;200', [log('3', '0;0', 'inside'), log('4', '0;0', 'more')]),
              finish('5', '0;0')], [line('1', '2'), line('2', '5'), line('3', '4')]]
    objects, = edit(before, after)

    inner = objects['loop']['ObjectCollection']['Objects'].drop(1)
    expect(inner.map { _1['RelativeMiddlePoint'] }).to eq(['100;60', '260;60'])
    expect(objects['loop']).to include('Size' => '360;120', 'RelativeMiddlePoint' => '330;150')
    expect(positions(objects)).to include('start' => '0;100', 'end' => '560;150')
  end

  it 'leaves alone what a growing loop does not reach' do
    looped = lambda do |id, steps|
      step(id, '250;150', type: 'LoopedActivity', size: '200;120', ObjectCollection: { 'Objects' => [3, *steps] })
    end
    before = [[start, looped.call('loop', [log('in', '100;60', 'inside')]), finish('end', '900;150')],
              [line('start', 'loop'), line('loop', 'end')]]
    after = [[start, looped.call('loop', [log('in', '0;0', 'inside'), log('new', '0;0', 'more')]),
              finish('end', '0;0')], [*before.last, line('in', 'new')]]
    objects, = edit(before, after)

    expect(positions(objects)).to include('loop' => '330;150', 'end' => '900;150')
  end

  it 'draws straight lines in the fields of older versions, also from a step without a position' do
    stored_start = start.except('RelativeMiddlePoint')
    before = [[stored_start, finish('end', '300;0')], [line('start', 'end')]]
    after = [[stored_start, log('new', '0;0', 'x'), finish('end', '0;0')],
             [line('start', 'new', curve: {}), line('new', 'end', curve: {})]]
    objects, flows = edit(before, after, version: '9.6.1')

    expect(objects['new']['RelativeMiddlePoint']).to eq('110;0')
    expect(flows.first).to include('OriginBezierVector' => '30;0', 'DestinationBezierVector' => '-30;0')
  end

  it 'gives a new loop the size its steps need' do
    inner = { 'Objects' => [3, log('in', '400;60', 'inside')] }
    added = step('new', '0;0', type: 'LoopedActivity', size: '300;200', ObjectCollection: inner)
    objects, = edit(
      [[start, finish('end', '100;100')], [line('start', 'end')]],
      [[start, added, finish('end', '0;0')], [line('start', 'new'), line('new', 'end')]]
    )

    expect(objects['new']).to include('Size' => '500;200', 'RelativeMiddlePoint' => '300;100')
    expect(positions(objects)).to include('end' => '600;100')
  end

  it 'finds a place for a step that nothing leads to, and for a retry' do
    merge = step('merge', '0;0', type: 'ExclusiveMerge', size: '40;40')
    before = [[start, finish('end', '100;100')], [line('start', 'end')]]
    objects, = edit(before, [[start, finish('end', '0;0'), log('alone', '100;100', 'x'), log('lead', '0;0', 'y')],
                             [line('start', 'end'), line('lead', 'end')]])
    expect(overlaps(objects)).to be_empty

    objects, = edit(before, [[start, merge, log('try', '0;0', 'x'), log('wait', '0;0', 'y'), finish('end', '0;0')],
                             [line('start', 'merge'), line('merge', 'try'), line('try', 'end'),
                              line('try', 'wait', error: true), line('wait', 'merge')]])
    expect(overlaps(objects)).to be_empty
  end

  def overlaps(objects) # rubocop:disable Metrics/AbcSize
    boxes = objects.transform_values do |step|
      step.values_at('RelativeMiddlePoint', 'Size').flat_map { _1.split(';').map(&:to_f) }
    end
    boxes.to_a.combination(2).select do |(_, one), (_, other)|
      [0, 1].all? { |axis| (one[axis] - other[axis]).abs < (one[axis + 2] + other[axis + 2]) / 2 }
    end
  end
end
# rubocop:enable Metrics/BlockLength
