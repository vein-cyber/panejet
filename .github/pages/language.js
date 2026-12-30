const languages = document.querySelectorAll(".language-picker a");
const preferenceKey = "panejet-language";

for (const link of languages) {
  link.addEventListener("click", () => {
    try {
      localStorage.setItem(preferenceKey, link.hreflang);
    } catch {
      // The link still works when browser storage is unavailable.
    }
  });
}

// Apply the saved choice at the site root. Explicit language URLs always
// open in the linked language and leave the preference alone.
if (location.pathname.endsWith("/")) {
  try {
    const preferredLanguage = localStorage.getItem(preferenceKey);
    const preferredPage = [...languages].find(
      (link) => link.hreflang === preferredLanguage && !link.hasAttribute("aria-current"),
    );
    if (preferredPage) {
      const destination = new URL(preferredPage.href);
      destination.search = location.search;
      destination.hash = location.hash;
      location.replace(destination);
    }
  } catch {
    // The site root defaults to Chinese when browser storage is unavailable.
  }
}
