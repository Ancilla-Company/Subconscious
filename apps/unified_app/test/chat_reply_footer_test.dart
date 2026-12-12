import 'package:core_business_logic/core_business_logic.dart' as core;
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';
import 'package:unified_app/features/chat/presentation/engine_chat_panel.dart';

EngineChatMessage tool(String id) => EngineChatMessage.tool(
  core.ToolCallInfo.tryParseRecord(
    '{"v":2,"toolCallId":"$id","toolName":"list_scans","status":"completed"}',
    id: id,
  )!,
);

void main() {
  test('only the last text part of a reply carries the footer', () {
    final List<EngineChatMessage> messages = <EngineChatMessage>[
      EngineChatMessage.user('Check my C: drive'),
      EngineChatMessage.assistant('Let me look at the scans.'),
      tool('t1'),
      EngineChatMessage.assistant('No scan for C: yet, starting one.'),
      tool('t2'),
      EngineChatMessage.assistant('C: is 92% full; the biggest folder is Downloads.'),
      EngineChatMessage.user('Thanks'),
      EngineChatMessage.assistant('You are welcome.'),
    ];
    final List<bool> footers = <bool>[
      for (int i = 0; i < messages.length; i++)
        assistantReplyPart(messages, i).isLast,
    ];
    expect(footers, <bool>[true, false, true, false, true, true, true, true]);
    expect(
      assistantReplyPart(messages, 5).replyText,
      'Let me look at the scans.\n\n'
      'No scan for C: yet, starting one.\n\n'
      'C: is 92% full; the biggest folder is Downloads.',
    );
    expect(assistantReplyPart(messages, 7).replyText, 'You are welcome.');
  });

  test('a reply that ends in a tool card keeps its footer on its last text', () {
    final List<EngineChatMessage> messages = <EngineChatMessage>[
      EngineChatMessage.user('Go'),
      EngineChatMessage.assistant('Working on it.'),
      tool('t1'),
    ];
    expect(assistantReplyPart(messages, 1).isLast, isTrue);
  });

  test('leaked tool-call markup is removed from stored replies', () {
    const String bar = '\uff5c';
    expect(
      stripToolCallMarkup('Let me check C: first.\n\n<${bar}DSML${bar}function_calls'),
      'Let me check C: first.',
    );
    expect(
      stripToolCallMarkup(
        'Before. <${bar}DSML${bar}function_calls>\n<${bar}DSML${bar}invoke name="x">'
        '</${bar}DSML${bar}invoke>\n</${bar}DSML${bar}function_calls> After.',
      ),
      'Before.  After.',
    );
    const String table = '| a | b |\n|---|---|\nx < y';
    expect(stripToolCallMarkup(table), table);
  });
}
