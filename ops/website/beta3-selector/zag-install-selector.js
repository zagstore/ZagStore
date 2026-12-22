/* Zag Store install selector: recommends one route; never downloads or signs anything itself.
   Rules (Beta 3):
   - Apple ID  -> Zag Loader. Containers is an option in Zag Loader 1.2.2 (development profile).
                  Zag VPN isn't possible: Apple ID profiles can't grant Packet Tunnel.
   - Certificate -> the Safari installer (Standard, or Zag VPN when the profile grants Packet Tunnel).
                  Containers isn't available: it needs development signing through Zag Loader. */
(function () {
  var root = document.getElementById("zag-install-selector");
  if (!root) return;
  var ready = root.getAttribute("data-containers") === "ready";
  var question = root.querySelector("[data-zag-containers-question]");
  if (ready && question) question.hidden = false;
  var $ = function (s) { return root.querySelector(s); };
  var value = function (n) { var c = root.querySelector('input[name="' + n + '"]:checked'); return c ? c.value : "no"; };
  var LOADER = "https://zagloader.zagstore.app/#download";
  var CERT = "#zag-install-certificate-panel";

  function decide() {
    var apple = value("signing") === "apple-id";
    var containers = ready && value("containers") === "yes";
    var vpn = value("vpn") === "yes";
    if (apple && vpn) return {
      title: "Zag VPN needs your own certificate",
      detail: "Apple ID signing can’t include Zag VPN, because Apple only grants Packet Tunnel to paid developer profiles. " +
              (containers ? "Install with Zag Loader and choose Include Zag Containers, without Zag VPN, or " : "Install with Zag Loader without Zag VPN, or ") +
              "choose ‘With my own certificate’ for Zag VPN.",
      label: "Download Zag Loader", href: LOADER };
    if (apple) return {
      title: containers ? "Zag Loader with Zag Containers" : "Zag Loader",
      detail: containers
        ? "In Zag Loader 1.2.2 or later, select Include Zag Containers before installing. Zag Loader asks Apple for the App Group the Containers runtime needs. Developer Mode must be on."
        : "Zag Loader installs Zag Store with your Apple ID and guides you through Signing Setup.",
      label: "Download Zag Loader", href: LOADER };
    if (containers) return {
      title: "Zag Containers isn’t available with a certificate",
      detail: "Zag Containers needs development signing, which Zag Loader sets up with your Apple ID. With your certificate you can install Zag Store" +
              (vpn ? " with Zag VPN" : "") + "; ordinary app signing works normally.",
      label: "Install with your certificate", href: CERT };
    return {
      title: vpn ? "Zag Store with Zag VPN, using your certificate" : "Zag Store, using your certificate",
      detail: vpn
        ? "Your provisioning profile must grant Packet Tunnel. The installer checks it and includes Zag VPN only when the profile supports it."
        : "Sign Zag Store in Safari with your .p12 certificate and .mobileprovision.",
      label: "Install with your certificate", href: CERT };
  }

  function render() {
    var r = decide();
    $("[data-zag-result-title]").textContent = r.title;
    $("[data-zag-result-detail]").textContent = r.detail;
    $("[data-zag-result-label]").textContent = r.label;
    $("[data-zag-result-action]").setAttribute("href", r.href);
  }
  root.addEventListener("change", render);
  render();
})();
