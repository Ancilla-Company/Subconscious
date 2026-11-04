import 'package:core_business_logic/core_business_logic.dart' as core;
import 'package:flutter_test/flutter_test.dart';
import 'package:unified_app/features/chat/engine_llm_provider.dart';

void main() {
  group('reloaded history keeps the elapsed/token footer', () {
    test(
      'replaceEngineHistory copies stored telemetry onto assistant bubbles',
      () {
        final EngineLlmProvider provider = EngineLlmProvider();
        provider.replaceEngineHistory(<core.ChatMessage>[
          const core.ChatMessage(
            uuid: 'u1',
            threadUuid: 't1',
            role: 'user',
            content: 'hello',
          ),
          const core.ChatMessage(
            uuid: 'a1',
            threadUuid: 't1',
            role: 'assistant',
            content: 'hi there',
            elapsed: Duration(milliseconds: 1500),
            totalTokens: 42,
          ),
        ]);

        final List<EngineChatMessage> history = provider.history.toList();
        final EngineChatMessage assistant = history.firstWhere(
          (EngineChatMessage m) =>
              m.origin == EngineChatMessageOrigin.assistant,
        );
        // The footer reads these: they must survive the rebuild from storage.
        expect(assistant.elapsed, const Duration(milliseconds: 1500));
        expect(assistant.tokens, 42);
        // Stored counts are authoritative, not estimates (no "~" would show).
        expect(assistant.tokensEstimated, isFalse);
      },
    );

    test('an assistant message with no stored telemetry shows no footer data', () {
      final EngineLlmProvider provider = EngineLlmProvider();
      provider.replaceEngineHistory(<core.ChatMessage>[
        const core.ChatMessage(
          uuid: 'a1',
          threadUuid: 't1',
          role: 'assistant',
          content: 'older reply before telemetry existed',
        ),
      ]);

      final EngineChatMessage assistant = provider.history.first;
      expect(assistant.elapsed, isNull);
      // Null/zero tokens mean the footer's "> 0" guard hides the count.
      expect(assistant.tokens ?? 0, 0);
    });
  });
}
