(() => {
  const status = document.getElementById("mimi-status");
  const form = document.getElementById("mimi-guest");
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = form.querySelector("button");
    button.disabled = true;
    status.textContent = "";
    try {
      const response = await fetch("/oauth/guest-session", {
        method: "POST",
        headers: {"Content-Type": "application/json",
                  "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]').content},
        body: JSON.stringify({code: form.elements.code.value.trim()})
      });
      if (!response.ok) throw new Error("This code is invalid or expired. Get a new code on the event page.");
      location.replace(form.dataset.returnTo);
    } catch (error) {
      status.textContent = error.message || "Couldn’t reach Mimi.";
      button.disabled = false;
    }
  });
})();
