const language = document.getElementById("lang")
const photo = document.getElementById("photo")
const previews = [...document.querySelectorAll("[data-photo]")]
const words = [...document.querySelectorAll("[data-ru]")].map(node => [node, node.textContent])
const captions = [...document.querySelectorAll("[data-alt]")].map(node => [node, node.alt])
const originalTitle = document.title

function showExample(item) {
  const src = item.dataset.photo + ".png"
  photo.src = src
  photo.alt = item.querySelector("summary").textContent
  for (const id of ["zoom", "full"]) document.getElementById(id).href = src
}

function localize(ru) {
  document.documentElement.lang = ru ? "ru" : "en"
  document.title = ru ? "VibeMonitoring — AI-агенты в строке меню Mac" : originalTitle
  language.textContent = ru ? "EN" : "RU"
  language.setAttribute("aria-label", ru ? "View in English" : "На русском")
  for (const [node, text] of words) node.textContent = ru ? node.dataset.ru : text
  for (const [node, alt] of captions) node.alt = ru ? node.dataset.alt : alt
  showExample(previews.find(item => item.open) || previews[0])
}

for (const item of previews) {
  item.addEventListener("toggle", () => {
    if (!item.open) return
    for (const peer of previews) if (item !== peer) peer.open = false
    showExample(item)
  })
}
language.hidden = false
language.onclick = () => localize(document.documentElement.lang !== "ru")
localize(navigator.language.toLowerCase().startsWith("ru"))
