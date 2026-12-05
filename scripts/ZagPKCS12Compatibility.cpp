#include "zag_pkcs12_inspect.h"
#include <fstream>
#include <iterator>
#include <iostream>
#include <stdexcept>
#include <string>
static std::vector<unsigned char> read(const char* path) {
    std::ifstream f(path, std::ios::binary);
    if (!f) throw std::runtime_error("missing fixture");
    return {std::istreambuf_iterator<char>(f), {}};
}
int main() {
    auto expected=read("cert.der");
    std::vector<unsigned char> der;
    auto test=[&](const char* label, const std::vector<unsigned char>& archive, const char* password, const char* error) {
        auto got=zag::inspectPKCS12(archive.data(),archive.size(),password,der);
        if ((error && (!got || std::string(got)!=error || !der.empty())) || (!error && (got || der!=expected))) {
            std::cerr << "FAIL " << label << ": " << (got?got:"ok") << '\n';
            return false;
        }
        std::cout << "PASS " << label << '\n'; return true;
    };
    bool ok=true;
    for (const char* name : {"modern.p12","legacy.p12","3des.p12","sha1mac.p12"}) {
        auto archive=read(name);
        ok &= test(name,archive,"test-only",nullptr);
        ok &= test("wrong password",archive,"wrong","integrity-failed");
        ok &= test("correct password after failure",archive,"test-only",nullptr);
    }
    auto archive=read("modern.p12");
    archive.push_back(0);
    ok &= test("trailing data",archive,"test-only","malformed");
    archive.resize(12);
    ok &= test("truncated",archive,"test-only","malformed");
    ok &= test("empty password",read("empty.p12"),"",nullptr);
    ok &= test("nonempty password cannot open empty password archive",read("empty.p12"),"wrong","integrity-failed");
    ok &= test("Unicode and special-character password",read("unicode.p12"),u8"тест-密碼!#",nullptr);
    ok &= test("certificate only",read("cert-only.p12"),"test-only","no-identity");
    ok &= test("no MAC",read("nomac.p12"),"test-only","no-integrity");
    return ok?0:1;
}
