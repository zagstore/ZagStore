#include "zag_components.h"

#include <array>
#include <filesystem>
#include <fstream>
#include <regex>
#include <stdexcept>
#include <openssl/crypto.h>
#include <openssl/kdf.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/rand.h>
#include <openssl/x509.h>

#ifdef _WIN32
#include <io.h>
#endif

namespace {
namespace fs = std::filesystem;

constexpr auto kMaximumComponents = 32;
constexpr size_t kMaximumKey = 65536;
constexpr size_t kMaximumCertificate = 65536;
constexpr size_t kMaximumManifest = 32 * 1024 * 1024;
constexpr size_t kMaximumInfo = 2 * 1024 * 1024;
constexpr size_t kMaximumResources = 32 * 1024 * 1024;

void Require(bool condition)
{
    if (!condition) throw std::runtime_error("invalid signing input");
}

void CheckPath(const fs::path& path)
{
#ifdef _WIN32
    // The pinned Zsign fork uses Win32 A APIs, including calls restricted
    // to MAX_PATH. Do not allow narrowing or truncation to change a path.
    Require(path.native().size() < 240);
    Require(GetACP() == CP_UTF8 || std::all_of(path.native().begin(), path.native().end(),
        [](wchar_t character) { return character > 0 && character <= 127; }));
    DWORD attributes = GetFileAttributesW(path.c_str());
    Require(attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_REPARSE_POINT));
#endif
    Require(!fs::is_symlink(fs::symlink_status(path)));
}

string ReadFile(const fs::path& path, size_t maximum)
{
    CheckPath(path);
    Require(fs::is_regular_file(path));
    auto size = fs::file_size(path);
    Require(size > 0 && size <= maximum);
    string contents(static_cast<size_t>(size), '\0');
    std::ifstream stream(path, std::ios::binary);
    Require(bool(stream.read(contents.data(), static_cast<std::streamsize>(size))) && stream.peek() == EOF);
    return contents;
}

jvalue ReadPlist(const fs::path& path, size_t maximum)
{
    jvalue plist;
    Require(plist.read_plist(ReadFile(path, maximum)) && plist.is_object());
    return plist;
}

struct KeyInput {
    std::array<char, kMaximumKey + 1> buffer{};
    ~KeyInput() { OPENSSL_cleanse(buffer.data(), buffer.size()); }
};

struct SigningRequest : ZagSignRequest {
    ~SigningRequest() { OPENSSL_cleanse(strKeyData.data(), strKeyData.size()); }
};

map<string, ZagComponentInput> ReadManifest(const fs::path& path)
{
    auto manifest = ReadPlist(path, kMaximumManifest);
    vector<string> names;
    Require(manifest.get_keys(names) && names.size() <= kMaximumComponents && manifest.has(""));
    map<string, ZagComponentInput> components;
    const std::regex extension(R"((PlugIns|Extensions)/[^/\\:]+\.appex)");
    for (const auto& name : names) {
        Require(name.empty() || std::regex_match(name, extension));
        const auto& value = manifest[name];
        Require(value.is_object() && value.size() == 2 &&
                value["provision"].is_data() && value["entitlements"].is_data());
        ZagComponentInput input{value["provision"].as_data(), value["entitlements"].as_data()};
        Require(!input.strProvData.empty() && !input.strEntitleData.empty());
        components.emplace(name, std::move(input));
    }
    return components;
}

bool IsMachO(const fs::path& path)
{
    std::array<unsigned char, 4> bytes{};
    std::ifstream stream(path, std::ios::binary);
    Require(stream.is_open());
    if (!stream.read(reinterpret_cast<char*>(bytes.data()), bytes.size())) return false;
    auto magic = (uint32_t(bytes[0]) << 24) | (uint32_t(bytes[1]) << 16) |
                 (uint32_t(bytes[2]) << 8) | uint32_t(bytes[3]);
    switch (magic) {
    case 0xfeedface: case 0xcefaedfe: case 0xfeedfacf: case 0xcffaedfe:
    case 0xcafebabe: case 0xbebafeca: case 0xcafebabf: case 0xbfbafeca:
        return true;
    default:
        return false;
    }
}

fs::path Executable(const fs::path& bundle)
{
    auto info = ReadPlist(bundle / "Info.plist", kMaximumInfo);
    string name = info["CFBundleExecutable"].as_string();
    Require(!name.empty() && name != "." && name != ".." && name.find_first_of("/\\:") == string::npos
            && name.back() != ' ' && name.back() != '.' && name.find('\0') == string::npos);
    auto path = bundle / fs::u8path(name);
    CheckPath(path);
    Require(fs::is_regular_file(path) && IsMachO(path));
    return path;
}

void CheckTree(const fs::path& app, const map<string, ZagComponentInput>& components)
{
    Require(app.is_absolute() && app.extension() == ".app");
    CheckPath(app);
    Require(fs::is_directory(app));
    set<fs::path> bundles{app};
    vector<fs::path> otherCode;
    for (const auto& entry : fs::recursive_directory_iterator(app)) {
        const auto& path = entry.path();
        CheckPath(path);
        if (entry.is_directory()) {
            const auto suffix = path.extension();
            Require(suffix != ".app" && suffix != ".xpc" && suffix != ".xctest" &&
                    path.filename() != "Watch" && path.filename() != "AppClips");
            if (suffix == ".appex") {
                Require(components.count(path.lexically_relative(app).generic_u8string()) == 1);
                bundles.insert(path);
            } else if (suffix == ".framework") {
                bundles.insert(path);
            }
        } else {
            Require(entry.is_regular_file() && fs::hard_link_count(path) == 1);
            if (IsMachO(path) && path.extension() != ".dylib") otherCode.push_back(path);
        }
    }
    for (const auto& entry : components) {
        if (!entry.first.empty()) Require(bundles.count(app / fs::u8path(entry.first)) == 1);
    }
    set<fs::path> executables;
    for (const auto& bundle : bundles) executables.insert(Executable(bundle));
    for (const auto& path : otherCode) Require(executables.count(path) == 1);
}

string HashResource(const fs::path& path)
{
    std::ifstream stream(path, std::ios::binary);
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> digest(EVP_MD_CTX_new(), &EVP_MD_CTX_free);
    Require(stream.is_open() && digest && EVP_DigestInit_ex(digest.get(), EVP_sha256(), nullptr) == 1);
    std::array<char, 16384> block{};
    while (stream) {
        stream.read(block.data(), block.size());
        Require(EVP_DigestUpdate(digest.get(), block.data(), static_cast<size_t>(stream.gcount())) == 1);
    }
    Require(stream.eof() && !stream.bad());
    std::array<unsigned char, EVP_MAX_MD_SIZE> bytes{};
    unsigned int length = 0;
    Require(EVP_DigestFinal_ex(digest.get(), bytes.data(), &length) == 1);
    return string(reinterpret_cast<const char*>(bytes.data()), length);
}

void VerifyResourceSeal(const fs::path& bundle)
{
    const auto executable = Executable(bundle);
    const auto seal = bundle / "_CodeSignature/CodeResources";
    auto resources = ReadPlist(seal, kMaximumResources);
    auto files = resources["files2"];
    Require(files.is_object());
    size_t verified = 0;
    for (const auto& entry : fs::recursive_directory_iterator(bundle)) {
        const auto& path = entry.path();
        auto relative = path.lexically_relative(bundle).generic_u8string();
        // These are precisely the files omitted by the pinned writer's
        // SHA-256 resource table. Info.plist has its own signed hash.
        if (entry.is_directory() || path == executable || path == seal || relative == "Info.plist"
            || relative == "PkgInfo" || path.filename() == ".DS_Store"
            || (path.filename() == "locversion.plist" && path.parent_path().extension() == ".lproj")) continue;
        const auto& hash = files[relative]["hash2"];
        Require(hash.is_data() && HashResource(path) == hash.as_data());
        ++verified;
    }
    Require(verified == files.size());
}

void VerifyCertificate(const string& der, const vector<string>& intermediates)
{
    const unsigned char* first = reinterpret_cast<const unsigned char*>(der.data());
    auto cursor = first;
    ZSignAsset asset;
    asset.m_bStrict = true;
    asset.m_arrExtraIntermediates = intermediates;
    std::unique_ptr<X509, decltype(&X509_free)> certificate(
        d2i_X509(nullptr, &cursor, static_cast<long>(der.size())), &X509_free);
    asset.m_x509Cert = certificate.get();
    std::unique_ptr<ASN1_OBJECT, decltype(&ASN1_OBJECT_free)> development(
        OBJ_txt2obj("1.2.840.113635.100.6.1.2", 1), &ASN1_OBJECT_free);
    string error;
    Require(certificate && cursor == first + der.size() && development &&
            X509_get_ext_by_OBJ(certificate.get(), development.get(), -1) >= 0);
    bool allowed = asset.SelectChain(error);
    X509_free(static_cast<X509*>(asset.m_x509Intermediate));
    Require(allowed);
}

#include "SealHandoff.inc"

void WriteIdentityDocument(const fs::path* certificatePath)
{
#ifdef _WIN32
    Require(_setmode(_fileno(stdin), _O_BINARY) != -1 && _setmode(_fileno(stdout), _O_BINARY) != -1);
#endif
    KeyInput input;
    const size_t length = std::fread(input.buffer.data(), 1, input.buffer.size(), stdin);
    Require(!std::ferror(stdin) && length > 0 && length <= kMaximumKey);
    char* keyStart = input.buffer.data();
    if (certificatePath) {
        auto separator = std::find(keyStart, keyStart + length, '\0');
        Require(separator != keyStart + length && separator - keyStart >= 8 && separator - keyStart <= 1024);
        keyStart = separator + 1;
    }
    const int keyLength = static_cast<int>(input.buffer.data() + length - keyStart);
    Require(keyLength > 0);
    std::unique_ptr<BIO, decltype(&BIO_free)> bio(BIO_new_mem_buf(keyStart, keyLength), BIO_free);
    Require(bool(bio));
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key(
        PEM_read_bio_PrivateKey(bio.get(), nullptr, [](char*, int, int, void*) { return 0; }, nullptr), EVP_PKEY_free);
    Require(bool(key));
    if (certificatePath) {
        const auto der = ReadFile(*certificatePath, kMaximumCertificate);
        const auto* first = reinterpret_cast<const unsigned char*>(der.data());
        auto cursor = first;
        std::unique_ptr<X509, decltype(&X509_free)> leaf(d2i_X509(nullptr, &cursor, static_cast<long>(der.size())), X509_free);
        Require(leaf && cursor == first + der.size() && X509_check_private_key(leaf.get(), key.get()) == 1);
        std::unique_ptr<PKCS12, decltype(&PKCS12_free)> p12(PKCS12_create(input.buffer.data(), "Zag Loader",
            key.get(), leaf.get(), nullptr, NID_aes_256_cbc, NID_aes_256_cbc, 100000, 100000, 0), PKCS12_free);
        Require(p12 && i2d_PKCS12_fp(stdout, p12.get()) == 1);
    } else {
        std::unique_ptr<X509_REQ, decltype(&X509_REQ_free)> req(X509_REQ_new(), X509_REQ_free);
        Require(req && X509_REQ_set_version(req.get(), 0) == 1 &&
            X509_NAME_add_entry_by_txt(X509_REQ_get_subject_name(req.get()), "CN", MBSTRING_ASC,
                reinterpret_cast<const unsigned char*>("Zag Loader"), -1, -1, 0) == 1 &&
            X509_REQ_set_pubkey(req.get(), key.get()) == 1 && X509_REQ_sign(req.get(), key.get(), EVP_sha256()) > 0 &&
            PEM_write_X509_REQ(stdout, req.get()) == 1);
    }
    Require(std::fflush(stdout) == 0);
}

int Run(const vector<fs::path>& args)
{
    if (args.size() == 2 && args[1] == "csr") {
        WriteIdentityDocument(nullptr);
        return 0;
    }
    if (args.size() == 3 && args[1] == "export-pkcs12") {
        WriteIdentityDocument(&args[2]);
        return 0;
    }
    if (args.size() == 3 && (args[1] == "seal-handoff" || args[1] == "seal-pairing")) {
        SealHandoff(args[2], args[1] == "seal-pairing");
        return 0;
    }
    vector<string> intermediates;
#ifdef ZAG_SIGNER_OFFLINE_TEST
    // Present only in the fixture executable. The shipping executable has
    // no path for supplying a custom signing authority.
#ifdef _WIN32
    std::array<wchar_t, 32768> fixtureAuthority{};
    auto length = GetEnvironmentVariableW(L"ZAG_SIGNER_FIXTURE_CA", fixtureAuthority.data(),
                                          static_cast<DWORD>(fixtureAuthority.size()));
    Require(length > 0 && length < fixtureAuthority.size());
    intermediates.push_back(ReadFile(fixtureAuthority.data(), kMaximumCertificate));
#else
    const char* fixtureAuthority = std::getenv("ZAG_SIGNER_FIXTURE_CA");
    Require(fixtureAuthority != nullptr);
    intermediates.push_back(ReadFile(fs::u8path(fixtureAuthority), kMaximumCertificate));
#endif
#endif
    bool sign = args.size() == 6 && args[1] == "sign";
    bool verify = args.size() == 5 && args[1] == "verify";
    bool certificate = args.size() == 3 && args[1] == "certificate";
    Require(sign || verify || certificate);
    if (certificate) {
        VerifyCertificate(ReadFile(args[2], kMaximumCertificate), intermediates);
        return 0;
    }
    const auto& app = args[2];
    SigningRequest request;
    request.strAppFolder = app.generic_u8string();
    request.strCertDER = ReadFile(args[sign ? 4 : 3], kMaximumCertificate);
    request.arrExtraIntermediates = intermediates;
    VerifyCertificate(request.strCertDER, intermediates);
    request.components = ReadManifest(args[sign ? 5 : 4]);
    CheckTree(app, request.components);
    string error;
    if (sign) {
        request.strBundleId = args[3].generic_u8string();
        Require(std::regex_match(request.strBundleId, std::regex(R"([A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+)")));
#ifdef _WIN32
        Require(_setmode(_fileno(stdin), _O_BINARY) != -1);
#endif
        KeyInput key;
        size_t length = std::fread(key.buffer.data(), 1, key.buffer.size(), stdin);
        Require(!std::ferror(stdin) && length > 0 && length <= kMaximumKey);
        request.strKeyData.assign(key.buffer.data(), length);
        OPENSSL_cleanse(key.buffer.data(), key.buffer.size());
        Require(ZagSignApp(request, error));
    }
    Require(ZagVerifyApp(request.strAppFolder, request.strCertDER, request.components, error));
    for (const auto& component : request.components) {
        VerifyResourceSeal(component.first.empty() ? app : app / fs::u8path(component.first));
    }
    return 0;
}

template<typename Character>
int Execute(int argc, Character* argv[])
{
    ZLog::SetLogLever(ZLog::E_NONE);
    try {
        return Run(vector<fs::path>(argv, argv + argc));
    } catch (const std::exception&) {
        std::fputs("Strict Zag Loader signing or verification failed.\n", stderr);
        return 1;
    }
}
}  // namespace

#ifdef _WIN32
int wmain(int argc, wchar_t* argv[]) { return Execute(argc, argv); }
#else
int main(int argc, char* argv[]) { return Execute(argc, argv); }
#endif
