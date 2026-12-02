const form = document.querySelector("form");
const button = form.querySelector("button");
const statusView = document.getElementById("status");
const price = document.getElementById("amount");
const merchantView = document.getElementById("merchant");
let merchant;
let sending = false;

async function currentMerchant() {
  const [tab] = await browser.tabs.query({active: true, currentWindow: true});
  const site = new URL(tab.url);
  if (!["https:", "http:"].includes(site.protocol) || !site.hostname) throw Error();
  return site.hostname;
}

async function loadSite() {
  try {
    merchant = await currentMerchant();
    merchantView.textContent = merchant;
    button.disabled = false;
  } catch {
    merchantView.textContent = "Open a store website and allow access to this tab.";
  }
}

price.addEventListener("input", () => price.setCustomValidity(""));
form.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!merchant || sending || !form.reportValidity()) return;
  if (!/[1-9]/.test(price.value)) {
    price.setCustomValidity("Enter a price greater than zero.");
    price.reportValidity();
    return;
  }
  sending = true;
  button.disabled = true;
  try {
    const current = await currentMerchant();
    if (merchant !== current) {
      merchant = current;
      merchantView.textContent = current;
      statusView.textContent = "The store changed. Review the hostname and compare again.";
      statusView.hidden = false;
      return;
    }
    const response = await browser.runtime.sendNativeMessage("com.stashed.personal", {
      action: "compare",
      merchant,
      amount: price.value,
      category: document.getElementById("category").value
    });
    if (!response?.opened) throw Error();
    window.close();
  } catch {
    statusView.textContent = "Stashed could not open this comparison. Check the current site and try again.";
    statusView.hidden = false;
  } finally {
    sending = false;
    button.disabled = false;
  }
});

loadSite();
