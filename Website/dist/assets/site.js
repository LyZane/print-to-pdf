document.addEventListener("click", (event) => {
  document.querySelectorAll("details.language-picker[open]").forEach((picker) => {
    if (!picker.contains(event.target)) picker.removeAttribute("open");
  });
});

document.addEventListener("keydown", (event) => {
  if (event.key !== "Escape") return;
  document.querySelectorAll("details.language-picker[open]").forEach((picker) => {
    picker.removeAttribute("open");
    picker.querySelector("summary")?.focus();
  });
});
