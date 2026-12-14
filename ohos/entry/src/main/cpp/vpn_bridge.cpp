#include <napi/native_api.h>

#include <array>
#include <string>

extern "C" {
char* ohosVpnSetup(char*, char*, char*, char*, int);
char* ohosVpnCertificate();
char* ohosVpnTakeRequest();
int ohosVpnAnswer(int, int);
char* ohosVpnStop();
int ohosVpnFailed();
void freeString(char*);
}

namespace {
constexpr size_t MaxArgument = 16384;

bool ReadString(napi_env env, napi_value value, std::string& str) {
  size_t size = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &size) != napi_ok ||
      size == 0 || size > MaxArgument) return false;
  str.resize(size + 1);
  if (napi_get_value_string_utf8(env, value, str.data(), str.size(), &size) != napi_ok) return false;
  str.resize(size);
  return str.find('\0') == std::string::npos;
}

napi_value OwnedString(napi_env env, char* text) {
  napi_value result = nullptr;
  if (text) {
    napi_create_string_utf8(env, text, NAPI_AUTO_LENGTH, &result);
    freeString(text);
  } else {
    napi_throw_error(env, nullptr, "No result from VPN core");
  }
  return result;
}

struct Operation {
  bool start;
  napi_deferred deferred = nullptr;
  napi_async_work work = nullptr;
  std::array<std::string, 4> args;
  int32_t port = 0;
  char* output = nullptr;
};

void Execute(napi_env, void* data) {
  auto& op = *static_cast<Operation*>(data);
  op.output = op.start
      ? ohosVpnSetup(op.args[0].data(), op.args[1].data(), op.args[2].data(), op.args[3].data(), op.port)
      : ohosVpnStop();
}

void Complete(napi_env env, napi_status status, void* data) {
  auto* op = static_cast<Operation*>(data);
  napi_value out;
  if (status == napi_ok && op->output) {
    napi_create_string_utf8(env, op->output, NAPI_AUTO_LENGTH, &out);
    napi_resolve_deferred(env, op->deferred, out);
  } else {
    napi_create_string_utf8(env, "VPN core operation was cancelled", NAPI_AUTO_LENGTH, &out);
    napi_reject_deferred(env, op->deferred, out);
  }
  if (op->output) freeString(op->output);
  napi_delete_async_work(env, op->work);
  delete op;
}

napi_value Queue(napi_env env, Operation* op) {
  napi_value name, promise;
  napi_create_string_utf8(env, "Hiddify VPN", NAPI_AUTO_LENGTH, &name);
  if (napi_create_promise(env, &op->deferred, &promise) != napi_ok ||
      napi_create_async_work(env, nullptr, name, Execute, Complete, op, &op->work) != napi_ok ||
      napi_queue_async_work(env, op->work) != napi_ok) {
    if (op->work) napi_delete_async_work(env, op->work);
    delete op;
    napi_throw_error(env, nullptr, "Could not schedule the VPN core");
    return nullptr;
  }
  return promise;
}

napi_value Start(napi_env env, napi_callback_info info) {
  napi_value argv[5];
  size_t argc = 5;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 5) {
    napi_throw_type_error(env, nullptr, "Expected VPN core arguments");
    return nullptr;
  }
  auto* op = new Operation{true};
  for (size_t i = 0; i < 4; ++i) {
    if (!ReadString(env, argv[i], op->args[i])) {
      delete op;
      napi_throw_type_error(env, nullptr, "Invalid VPN core argument");
      return nullptr;
    }
  }
  if (napi_get_value_int32(env, argv[4], &op->port) != napi_ok) {
    delete op;
    napi_throw_type_error(env, nullptr, "Invalid control port");
    return nullptr;
  }
  return Queue(env, op);
}

napi_value Stop(napi_env env, napi_callback_info) { return Queue(env, new Operation{false}); }
napi_value Certificate(napi_env env, napi_callback_info) { return OwnedString(env, ohosVpnCertificate()); }
napi_value TakeRequest(napi_env env, napi_callback_info) { return OwnedString(env, ohosVpnTakeRequest()); }

napi_value Failed(napi_env env, napi_callback_info) {
  napi_value value;
  napi_get_boolean(env, ohosVpnFailed() != 0, &value);
  return value;
}
napi_value Answer(napi_env env, napi_callback_info info) {
  int32_t id, fd;
  napi_value argv[2], result;
  size_t argc = 2;
  if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 2 ||
      napi_get_value_int32(env, argv[0], &id) != napi_ok ||
      napi_get_value_int32(env, argv[1], &fd) != napi_ok) {
    napi_throw_type_error(env, nullptr, "Expected request ID and file descriptor");
    return nullptr;
  }
  napi_get_boolean(env, ohosVpnAnswer(id, fd) != 0, &result);
  return result;
}

napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor props[] = {
    {"start", nullptr, Start, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"stop", nullptr, Stop, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"certificate", nullptr, Certificate, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"failed", nullptr, Failed, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"takeTunRequest", nullptr, TakeRequest, nullptr, nullptr, nullptr, napi_default, nullptr},
    {"answerTun", nullptr, Answer, nullptr, nullptr, nullptr, napi_default, nullptr},
  };
  napi_define_properties(env, exports, sizeof(props) / sizeof(props[0]), props);
  return exports;
}

napi_module module = {1, 0, nullptr, Init, "hiddify_vpn_bridge", nullptr, {0}};
}

extern "C" __attribute__((constructor)) void RegisterHiddifyVpnBridge() { napi_module_register(&module); }
