local protocol = require("nippy.protocol")

local cases = {}
local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fs.normalize(vim.fn.fnamemodify(source, ":p:h:h:h"))
local fixture_root = root .. "/tests/fixtures/protocol"
local fixture_names = {
  "success",
  "stream",
  "display",
  "error",
  "completion",
}

local function load_fixture(name)
  local path = fixture_root .. "/" .. name .. ".json"
  local content = table.concat(vim.fn.readfile(path), "\n")
  return vim.json.decode(content)
end

local function assert_rejected(message, expected)
  local valid, err = protocol.validate(message)
  assert(valid == nil, "invalid message was accepted")
  assert(
    err:find(expected, 1, true),
    string.format("expected %q in error %q", expected, err)
  )
end

function cases.test_shared_protocol_fixtures_are_valid()
  for _, name in ipairs(fixture_names) do
    local valid, err = protocol.validate(load_fixture(name))
    assert(valid, name .. ": " .. tostring(err))
  end
end

function cases.test_shared_protocol_fixtures_round_trip()
  for _, name in ipairs(fixture_names) do
    local message = load_fixture(name)
    local line, err = protocol.encode_line(message)
    assert(line, name .. ": " .. tostring(err))
    assert(line:sub(-1) == "\n")
    assert(not line:sub(1, -2):find("\n", 1, true))

    local decoded, decode_err = protocol.decode_line(line:sub(1, -2))
    assert(decoded, name .. ": " .. tostring(decode_err))
    assert(vim.deep_equal(decoded, message), name .. " did not round trip")
  end
end

function cases.test_invalid_execute_messages_are_rejected()
  local wrong_version = load_fixture("success")
  wrong_version.protocol = 2
  assert_rejected(wrong_version, "unsupported protocol")

  local bad_id = load_fixture("success")
  bad_id.request_id = 0
  assert_rejected(bad_id, "outside the supported range")

  local unknown = load_fixture("success")
  unknown.op = "unknown"
  assert_rejected(unknown, "unknown operation")

  local ambiguous = load_fixture("success")
  ambiguous.event = "stream"
  assert_rejected(ambiguous, "exactly one")
end

function cases.test_frame_cell_marker_must_be_boolean()
  local message = load_fixture("error")
  message.frames[1].cell = "yes"
  assert_rejected(message, "cell must be a boolean")
end

function cases.test_started_event_is_valid_without_an_output_sequence()
  local valid, err = protocol.validate({
    protocol = 1,
    request_id = 7,
    event = "started",
  })
  assert(valid, err)
end

function cases.test_actions_and_rendering_hints_are_validated()
  for _, operation in ipairs({ "inspect", "summary" }) do
    local valid, err = protocol.validate({
      protocol = 1,
      request_id = 8,
      op = operation,
      expression = "model.layer",
      display_width = 100,
      display_height = 20,
      formatters = { pandas = "auto" },
    })
    assert(valid, err)
  end

  local message = load_fixture("success")
  message.display_width = 0
  assert_rejected(message, "outside the supported range")
  message = load_fixture("success")
  message.formatters = "auto"
  assert_rejected(message, "formatters must be an object")
end

function cases.test_decode_rejects_newlines_and_oversized_records()
  local decoded, newline_err = protocol.decode_line("{}\n")
  assert(decoded == nil)
  assert(newline_err:find("unescaped newline", 1, true))

  local oversized = string.rep(" ", protocol.MAX_LINE_BYTES + 1)
  local large, large_err = protocol.decode_line(oversized)
  assert(large == nil)
  assert(large_err:find("exceeds maximum size", 1, true))
end

function cases.test_encode_rejects_oversized_messages()
  local message = load_fixture("success")
  message.code = string.rep("x", protocol.MAX_LINE_BYTES)

  local encoded, err = protocol.encode_line(message)
  assert(encoded == nil)
  assert(err:find("exceeds maximum size", 1, true))
end

function cases.test_decoder_handles_partial_and_combined_reads()
  local messages = {}
  local errors = {}
  local decoder = protocol.new_decoder(function(message)
    table.insert(messages, message)
  end, function(err)
    table.insert(errors, err)
  end)
  local first = assert(protocol.encode_line(load_fixture("stream")))
  local second = assert(protocol.encode_line(load_fixture("completion")))

  assert(decoder:feed(first:sub(1, 7)))
  assert(#messages == 0)
  assert(decoder:feed(first:sub(8) .. second))
  assert(#messages == 2)
  assert(messages[1].event == "stream")
  assert(messages[2].event == "complete")
  assert(decoder:feed(nil))
  assert(#errors == 0)
end

function cases.test_decoder_rejects_invalid_and_incomplete_records()
  local errors = {}
  local decoder = protocol.new_decoder(function()
    error("invalid records must not be dispatched")
  end, function(err)
    table.insert(errors, err)
  end)

  assert(decoder:feed('{"protocol":2}\n') == nil)
  assert(errors[1]:find("unsupported protocol", 1, true))

  local incomplete_errors = {}
  decoder = protocol.new_decoder(function() end, function(err)
    table.insert(incomplete_errors, err)
  end)
  assert(decoder:feed("{"))
  assert(decoder:feed(nil) == nil)
  assert(incomplete_errors[1]:find("incomplete record", 1, true))
end

function cases.test_decoder_rejects_oversized_unterminated_record_early()
  local reported
  local decoder = protocol.new_decoder(function() end, function(err)
    reported = err
  end)

  local oversized = string.rep("x", protocol.MAX_LINE_BYTES + 1)
  assert(decoder:feed(oversized) == nil)
  assert(reported:find("exceeds maximum size", 1, true))
end

return cases
