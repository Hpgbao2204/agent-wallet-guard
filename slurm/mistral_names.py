"""Server plugin for Mistral (vllm serve --tool-parser-plugin). It limits the name of a tool call to the tools of the request.

The grammar of mistral_common accepts any text as the name if no tool is strict, so a name can run on until the token limit,
and the server then refuses the next request of the conversation. Prompts and arguments stay as they are.
"""
from dataclasses import replace

from mistral_common.guidance import grammar_factory

_text_grammar_spec = grammar_factory._text_grammar_spec


def _named(request):
    spec = _text_grammar_spec(request=request)
    return replace(spec, force_tool_names=True) if spec and spec.tools else spec


grammar_factory._text_grammar_spec = _named
