"""Common style of the figures: Times, colour, white background, sized for IEEE columns."""
import matplotlib as mpl

mpl.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

COLUMN, PAGE = 3.5, 7.16  # inches
BLUE, ORANGE, AQUA, YELLOW, MAGENTA, GREEN, VIOLET, RED = (
    "#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647")
INK, MUTED, GRID = "#222222", "#666666", "#e4e4e4"

plt.rcParams.update({
    "font.family": "serif", "font.serif": ["Tinos", "Times New Roman", "Liberation Serif"],
    "mathtext.fontset": "stix", "font.size": 7, "axes.titlesize": 7.2, "axes.labelsize": 7,
    "xtick.labelsize": 6.3, "ytick.labelsize": 6.3, "legend.fontsize": 6.4, "legend.frameon": False,
    "axes.linewidth": 0.6, "axes.edgecolor": "#555555", "axes.grid": True, "grid.color": GRID, "grid.linewidth": 0.5,
    "axes.axisbelow": True, "axes.spines.top": False, "axes.spines.right": False, "lines.linewidth": 1.2,
    "xtick.major.width": 0.5, "ytick.major.width": 0.5, "xtick.major.size": 2.2, "ytick.major.size": 2.2,
    "xtick.minor.size": 0, "ytick.minor.size": 0, "axes.titlepad": 3.5, "axes.labelpad": 2, "legend.handlelength": 1.5,
    "pdf.fonttype": 42, "savefig.dpi": 220,
})


def title(ax, i, text):
    ax.set_title(f"({chr(97 + i)}) {text}", loc="left", color=INK)


def save(fig, path):
    fig.savefig(path.with_suffix(".pdf"))
    fig.savefig(path.with_suffix(".png"))
    plt.close(fig)
